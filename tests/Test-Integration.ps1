<#
.SYNOPSIS
    Integration tests of FastWrappers-TSQL, with the real FastTransfer and FastBCP binaries.

.DESCRIPTION
    Runs on an instance where FastWrappers-TSQL is installed. The rows are compared between the source and
    the target, not only counted. The script creates its own databases (FWIT_*), login (FWIT_login), users
    and work directory, and removes them at the end. It stops if one of them already exists.
    In the FastWrappers-TSQL database, it also creates FWIT_cert and FWIT_key (with a master key if there is
    none), and adds the directories of the tests to dbo.AllowedDirectories: during the tests, the other calls
    must use a directory of this list. All this is removed at the end, and what existed before is kept.

    Needs: sysadmin on the instance, SQL Server authentication enabled, TCP enabled (adbc_mssql), and a
    license with the ADBC driver block for the adbc_* and backup_* cases.
    Not run in CI: the binaries and the license are not available there.

.EXAMPLE
    powershell -File tests\Test-Integration.ps1 -ServerInstance 'localhost\SS2025' -WorkDir D:\temp\fwit
#>
param(
    [Parameter(Mandatory = $true)][string]$ServerInstance,
    # Created by the script. The SQL Server service account gets the modify permission on it.
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [string]$FastTransferDir = 'D:\FastTransfer\latest',
    [string]$FastBCPDir = 'D:\FastBCP\latest',
    # Regular expression on the names of the cases
    [string]$Only = '.',
    [int]$Parallel = 4,
    [switch]$KeepObjects
)

$ErrorActionPreference = 'Stop'
$ConnectionString = "Server=$ServerInstance;Integrated Security=True;TrustServerCertificate=True;Pooling=False;Database="

function Invoke-Sql([string]$Sql, [string]$Database = 'master') {
    $connection = New-Object System.Data.SqlClient.SqlConnection($ConnectionString + $Database)
    $connection.Open()
    try {
        $last = $null
        foreach ($batch in [regex]::Split($Sql, '(?im)^\s*GO\s*$')) {
            if ([string]::IsNullOrWhiteSpace($batch)) { continue }
            $command = $connection.CreateCommand()
            $command.CommandText = $batch
            $command.CommandTimeout = 120
            $last = $command.ExecuteScalar()
        }
        return $last
    }
    finally { $connection.Close() }
}

# ---------------------------------------------------------------------
# Preparation
# ---------------------------------------------------------------------
if (Test-Path $WorkDir) { throw "$WorkDir already exists" }
$existing = Invoke-Sql "SELECT (SELECT COUNT(*) FROM sys.databases WHERE name LIKE 'FWIT[_]%') + (SELECT COUNT(*) FROM sys.server_principals WHERE name = 'FWIT_login')"
if ($existing -ne 0) { throw "FWIT_* databases or login already exist on $ServerInstance" }
$existing = Invoke-Sql "SELECT (SELECT COUNT(*) FROM sys.certificates WHERE name = 'FWIT_cert') + (SELECT COUNT(*) FROM sys.asymmetric_keys WHERE name = 'FWIT_key')" 'FastWrappers-TSQL'
if ($existing -ne 0) { throw "FWIT_cert or FWIT_key already exist in FastWrappers-TSQL" }
$hadMasterKey = (Invoke-Sql "SELECT COUNT(*) FROM sys.symmetric_keys WHERE name = '##MS_DatabaseMasterKey##'" 'FastWrappers-TSQL') -ne 0
$addedDirectories = @()

$service = Invoke-Sql "SELECT TOP 1 service_account FROM sys.dm_server_services WHERE servicename LIKE 'SQL Server (%'"
$account = Invoke-Sql "SELECT SUSER_SNAME()"
$version = Invoke-Sql "SELECT clr_name FROM sys.assemblies WHERE name = 'FastWrappers_TSQL'" 'FastWrappers-TSQL'
Write-Host "Assembly: $version"
Write-Host "Service account: $service"

# A password with the characters that break a badly quoted command line or connection string
$password = 'a"b\c; d''{e}=' + [guid]::NewGuid().ToString('N').Substring(0, 12) + 'A1\'
$sqlPassword = $password.Replace("'", "''")

function Remove-TestObjects {
    Invoke-Sql @"
DECLARE @sql nvarchar(max) = N'';
SELECT @sql += N'ALTER DATABASE ' + QUOTENAME(name) + N' SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE ' + QUOTENAME(name) + N';' FROM sys.databases WHERE name IN ('FWIT_src','FWIT_tgt','FWIT_bak');
EXEC (@sql);
IF SUSER_ID('FWIT_login') IS NOT NULL DROP LOGIN FWIT_login;
"@ | Out-Null
    Invoke-Sql "DROP USER IF EXISTS FWIT_member; DROP USER IF EXISTS FWIT_other;
        IF CERT_ID('FWIT_cert') IS NOT NULL DROP CERTIFICATE FWIT_cert;
        IF ASYMKEY_ID('FWIT_key') IS NOT NULL DROP ASYMMETRIC KEY FWIT_key;" 'FastWrappers-TSQL' | Out-Null
    foreach ($directory in $script:addedDirectories) { Invoke-Sql "DELETE dbo.AllowedDirectories WHERE DirectoryPath = N'$directory'" 'FastWrappers-TSQL' | Out-Null }
    if (-not $hadMasterKey) { Invoke-Sql "IF EXISTS (SELECT * FROM sys.symmetric_keys WHERE name = '##MS_DatabaseMasterKey##') DROP MASTER KEY;" 'FastWrappers-TSQL' | Out-Null }
    if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force }
}

New-Item -ItemType Directory -Path $WorkDir, "$WorkDir\secrets", "$WorkDir\bak", "$WorkDir\out", "$WorkDir\logs" | Out-Null
$WorkDir = (Resolve-Path $WorkDir).Path
& icacls $WorkDir /grant "${service}:(OI)(CI)M" /Q | Out-Null
[IO.File]::WriteAllText("$WorkDir\secrets\fwit", $password)
[IO.File]::WriteAllText("$WorkDir\query.sql", 'SELECT * FROM "dbo"."src" WHERE id <= 1234')
[IO.File]::WriteAllText("$WorkDir\in.csv", "id,name`n1,abc`n2,de`n3,f`n")
@{
    Secrets = @{ File = @{ Directory = "$WorkDir\secrets" } }
    Serilog = @{
        Using = @('Serilog.Sinks.Console'); MinimumLevel = 'Information'
        WriteTo = @(@{ Name = 'Console'; Args = @{ outputTemplate = '{Timestamp:HH:mm:ss.fff} -|- {Level:u} -|- {Message}{NewLine}{Exception}' } })
        Properties = @{ LogDirectory = "$WorkDir\logs" }
    }
} | ConvertTo-Json -Depth 8 | Set-Content "$WorkDir\settings.json" -Encoding Ascii

try {
    Invoke-Sql @"
CREATE DATABASE FWIT_src; ALTER DATABASE FWIT_src SET RECOVERY SIMPLE;
CREATE DATABASE FWIT_tgt; ALTER DATABASE FWIT_tgt SET RECOVERY SIMPLE;
CREATE DATABASE FWIT_bak; ALTER DATABASE FWIT_bak SET RECOVERY FULL;
CREATE LOGIN FWIT_login WITH PASSWORD = '$sqlPassword', CHECK_POLICY = OFF;
GO
USE FWIT_src;
CREATE USER FWIT_login; ALTER ROLE db_owner ADD MEMBER FWIT_login;
IF SUSER_ID('$service') IS NOT NULL AND USER_ID('$service') IS NULL BEGIN CREATE USER [$service]; ALTER ROLE db_owner ADD MEMBER [$service]; END
GO
CREATE PARTITION FUNCTION pf_year(date) AS RANGE RIGHT FOR VALUES ('20250101','20260101');
CREATE PARTITION SCHEME ps_year AS PARTITION pf_year ALL TO ([PRIMARY]);
GO
WITH n AS (SELECT TOP 60000 ROW_NUMBER() OVER (ORDER BY (SELECT 1)) id FROM sys.all_columns a CROSS JOIN sys.all_columns b)
SELECT ISNULL(CAST(id AS bigint), 0) id,
       CAST(N'label ' + NCHAR(233) + NCHAR(8364) + NCHAR(20013) + N' "q" | \ ' + CAST(id AS nvarchar(20)) AS nvarchar(100)) label,
       CASE WHEN id % 7 = 0 THEN NULL ELSE CAST(id / 3.0 AS decimal(18,4)) END amount,
       ISNULL(CAST(DATEADD(day, id % 900, '20240101') AS date), '19000101') d,
       DATEADD(ms, id * 37, CAST('2024-01-01T00:00:00' AS datetime2(3))) dt,
       CAST(id % 2 AS bit) flag, CAST(id AS binary(8)) bin, CAST(id * 1.5 AS float) f,
       CAST(CASE id % 4 WHEN 0 THEN 'FR' WHEN 1 THEN 'DE' WHEN 2 THEN 'ES' ELSE 'IT' END AS char(2)) country
INTO dbo.src FROM n;
ALTER TABLE dbo.src ADD CONSTRAINT pk_src PRIMARY KEY (id);
CREATE TABLE dbo.src_part (id bigint NOT NULL, label nvarchar(100) NULL, amount decimal(18,4) NULL, d date NOT NULL, dt datetime2(3) NULL, flag bit NULL, bin binary(8) NULL, f float NULL, country char(2) NULL) ON ps_year(d);
INSERT dbo.src_part SELECT * FROM dbo.src;
GO
USE FWIT_tgt;
CREATE USER FWIT_login; ALTER ROLE db_owner ADD MEMBER FWIT_login;
IF SUSER_ID('$service') IS NOT NULL AND USER_ID('$service') IS NULL BEGIN CREATE USER [$service]; ALTER ROLE db_owner ADD MEMBER [$service]; END
GO
USE FWIT_bak;
SELECT TOP 5000 ISNULL(ROW_NUMBER() OVER (ORDER BY (SELECT 1)), 0) id, CAST(N'x' + a.name AS nvarchar(200)) label INTO dbo.orders FROM sys.all_columns a CROSS JOIN sys.all_columns b;
ALTER TABLE dbo.orders ADD CONSTRAINT pk_orders PRIMARY KEY (id);
BACKUP DATABASE FWIT_bak TO DISK = '$WorkDir\bak\full.bak' WITH INIT, COMPRESSION;
INSERT dbo.orders SELECT id + 5000, label FROM dbo.orders WHERE id <= 100;
BACKUP DATABASE FWIT_bak TO DISK = '$WorkDir\bak\diff.bak' WITH INIT, DIFFERENTIAL;
DELETE dbo.orders WHERE id <= 50;
WAITFOR DELAY '00:00:01.200';
"@ | Out-Null
    $pointInTime = Invoke-Sql "SELECT CONVERT(varchar(23), SYSDATETIME(), 126)"
    Invoke-Sql "WAITFOR DELAY '00:00:01.200'; DELETE dbo.orders WHERE id <= 4000; BACKUP LOG FWIT_bak TO DISK = '$WorkDir\bak\log.trn' WITH INIT;" 'FWIT_bak' | Out-Null
    Invoke-Sql @"
CREATE USER FWIT_member WITHOUT LOGIN; ALTER ROLE FastTransfer_Executor ADD MEMBER FWIT_member;
CREATE USER FWIT_other WITHOUT LOGIN;
EXEC dbo.CreateEncryptionCertificate @MasterKeyPassword = N'Tmp-$([guid]::NewGuid())', @CertificateName = N'FWIT_cert';
CREATE ASYMMETRIC KEY FWIT_key WITH ALGORITHM = RSA_2048;
GRANT CONTROL ON ASYMMETRIC KEY::FWIT_key TO FastWrappers_KeyReader;
"@ 'FastWrappers-TSQL' | Out-Null
    foreach ($directory in $FastTransferDir, $FastBCPDir, $WorkDir) {
        $added = Invoke-Sql "INSERT dbo.AllowedDirectories SELECT N'$directory' WHERE NOT EXISTS (SELECT * FROM dbo.AllowedDirectories WHERE DirectoryPath = N'$directory'); SELECT @@ROWCOUNT;" 'FastWrappers-TSQL'
        if ($added -eq 1) { $script:addedDirectories += $directory }
    }

    # ---------------------------------------------------------------------
    # Cases: T-SQL to run, then a query that returns 1 when the result is the expected one.
    # @T is replaced by the target table of the case. Error: text expected in the error of the call.
    # ---------------------------------------------------------------------
    $sourceNative = "@sourceConnectionType='mssql', @sourceServer='$ServerInstance', @isSourceTrusted=1, @sourceDatabase='FWIT_src'"
    $sourceAdbc = $sourceNative.Replace("'mssql'", "'adbc_mssql'")
    $sourceLogin = "@sourceConnectionType='mssql', @sourceServer='$ServerInstance', @sourceUser='FWIT_login', @sourceDatabase='FWIT_src'"
    $sourceBackup = "@sourceConnectionType='backup_mssql', @sourceServer='$WorkDir\bak\'"
    $table = "@sourceSchema='dbo', @sourceTable='src'"
    $partitioned = "@sourceSchema='dbo', @sourceTable='src_part'"
    $target = "@targetConnectionType='msbulk', @targetServer='$ServerInstance', @isTargetTrusted=1, @targetDatabase='FWIT_tgt', @targetSchema='dbo', @targetTable='@T'"
    $targetAdbc = $target.Replace("'msbulk'", "'adbc_mssql'")
    $transfer = "EXEC dbo.xp_RunFastTransfer_secure @fastTransferDir='$FastTransferDir', @noBanner=1, "
    $export = "EXEC dbo.xp_RunFastBCP_secure @fastBCPDir='$FastBCPDir', @nobanner=1, @connectionType='mssql', @sourceserver='$ServerInstance', @isTrusted=1, @sourcedatabase='FWIT_src', "
    $emptyTarget = "SELECT TOP 0 * INTO FWIT_tgt.dbo.[@T] FROM FWIT_src.dbo.src UNION ALL SELECT TOP 0 * FROM FWIT_src.dbo.src;"
    function Get-SameRows([string]$Filter = '1=1', [string]$Columns = '*') {
        "SELECT CASE WHEN (SELECT COUNT_BIG(*) FROM FWIT_tgt.dbo.[@T]) = (SELECT COUNT_BIG(*) FROM FWIT_src.dbo.src WHERE $Filter)
            AND NOT EXISTS (SELECT $Columns FROM FWIT_src.dbo.src WHERE $Filter EXCEPT SELECT $Columns FROM FWIT_tgt.dbo.[@T]) THEN 1 ELSE 0 END"
    }
    function Get-RowCount([int]$Count) { "SELECT CASE WHEN COUNT_BIG(*) = $Count THEN 1 ELSE 0 END FROM FWIT_tgt.dbo.[@T]" }

    $script:cases = New-Object System.Collections.ArrayList
    function Add-Case([string]$Name, [string]$Setup, [string]$Call, [string]$Check, [string]$ExpectedError = '') {
        if ($Name -notmatch $Only) { return }
        $t = 't{0:000}' -f $script:cases.Count
        [void]$script:cases.Add([pscustomobject]@{ Name = $Name; Setup = $Setup.Replace('@T', $t); Call = $Call.Replace('@T', $t); Check = $Check.Replace('@T', $t); ExpectedError = $ExpectedError })
    }
    $same = Get-SameRows

    # Parallel methods, native types
    Add-Case 'native: None' $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append'" $same
    foreach ($method in 'Random', 'RangeId', 'Ntile') {
        Add-Case "native: $method" $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @method='$method', @distributeKeyColumn='id', @degree=3" $same
    }
    Add-Case 'native: DataDriven' $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @method='DataDriven', @distributeKeyColumn='country', @degree=3" $same
    Add-Case 'native: DataDriven with a query' $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @method='DataDriven', @distributeKeyColumn='country', @dataDrivenQuery='SELECT DISTINCT country FROM dbo.src WHERE country IN (''FR'',''IT'')', @degree=2" (Get-SameRows "country IN ('FR','IT')")
    Add-Case 'native: DBPartition' $emptyTarget "$transfer $sourceNative, $partitioned, $target, @loadMode='Append', @method='DBPartition', @degree=3" $same
    foreach ($parts in 'year', 'year,month', 'year,month,day', 'year,week') {
        Add-Case "native: Timepartition ($parts)" $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @method='Timepartition', @distributeKeyColumn='(d,$parts)', @degree=4" $same
    }
    Add-Case 'native: Physical' $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @method='Physical', @degree=3" $same
    Add-Case 'native: Physloc (deprecated)' $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @method='physloc', @degree=3" $same
    Add-Case 'native: negative degree' $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @method='RangeId', @distributeKeyColumn='id', @degree=-8" $same

    # Load modes, mapping, source of the rows
    Add-Case 'load: Append keeps the rows' "$emptyTarget INSERT FWIT_tgt.dbo.[@T] SELECT * FROM FWIT_src.dbo.src WHERE id<=10;" "$transfer $sourceNative, @query='SELECT * FROM dbo.src WHERE id>10', $target, @loadMode='append'" $same
    Add-Case 'load: Truncate removes the rows' "$emptyTarget INSERT FWIT_tgt.dbo.[@T] SELECT * FROM FWIT_src.dbo.src WHERE id<=10;" "$transfer $sourceNative, $table, $target, @loadMode='Truncate'" $same
    Add-Case 'load: Create a missing table' '' "$transfer $sourceNative, $table, $target, @loadMode='Create'" $same
    Add-Case 'load: Create truncates an existing table' "$emptyTarget INSERT FWIT_tgt.dbo.[@T] SELECT * FROM FWIT_src.dbo.src WHERE id<=10;" "$transfer $sourceNative, $table, $target, @loadMode='Create'" $same
    Add-Case 'load: Create allvarchar' '' "$transfer $sourceNative, $table, $target, @loadMode='Create', @inferDataType='allvarchar'" "SELECT CASE WHEN COUNT(*) = SUM(CASE WHEN TYPE_NAME(system_type_id) LIKE '%varchar' THEN 1 ELSE 0 END) THEN 1 ELSE 0 END FROM FWIT_tgt.sys.columns WHERE object_id=OBJECT_ID('FWIT_tgt.dbo.[@T]')"
    Add-Case 'load: work tables' $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @useWorkTables=1, @method='RangeId', @distributeKeyColumn='id', @degree=2" $same
    Add-Case 'load: batch size' $emptyTarget "$transfer $sourceNative, $table, $target, @loadMode='Append', @batchSize=7000" $same
    Add-Case 'map: Name, other column order' "SELECT TOP 0 country, label, id INTO FWIT_tgt.dbo.[@T] FROM FWIT_src.dbo.src UNION ALL SELECT TOP 0 country, label, id FROM FWIT_src.dbo.src;" "$transfer $sourceNative, @query='SELECT id, label, country FROM dbo.src', $target, @loadMode='Append', @mapmethod='Name'" (Get-SameRows '1=1' 'id, label, country')
    Add-Case 'source: quoted identifiers and literals' $emptyTarget "$transfer $sourceNative, @query='SELECT * FROM ""dbo"".""src"" WHERE ""country"" = ''FR'' AND label LIKE N''%""q"" | \ %''', $target, @loadMode='Append'" (Get-SameRows "country='FR'")
    Add-Case 'source: query on several lines' $emptyTarget "$transfer $sourceNative, @query='SELECT *`r`n  FROM dbo.src`r`n WHERE id <= 500', $target, @loadMode='Append'" (Get-SameRows 'id<=500')
    Add-Case 'source: fileInput' $emptyTarget "$transfer $sourceNative, @fileInput='$WorkDir\query.sql', $target, @loadMode='Append'" (Get-SameRows 'id<=1234')
    Add-Case 'source: query + Physical' $emptyTarget "$transfer $sourceNative, $table, @query='SELECT * FROM dbo.src WHERE id<=20000', $target, @loadMode='Append', @method='Physical', @degree=2" (Get-SameRows 'id<=20000')
    Add-Case 'source: odbc connection string' $emptyTarget "DECLARE @cs nvarchar(4000)=dbo.EncryptString('Driver={ODBC Driver 18 for SQL Server};Server=$ServerInstance;Database=FWIT_src;Trusted_Connection=yes;TrustServerCertificate=yes'); $transfer @sourceConnectionType='odbc', @sourceConnectStringSecure=@cs, @query='SELECT * FROM dbo.src', $target, @loadMode='Append'" $same
    Add-Case 'source: oledb provider' $emptyTarget "$transfer $($sourceNative.Replace("'mssql'", "'oledb'")), @sourceProvider='MSOLEDBSQL', $table, $target, @loadMode='Append'" $same

    # Credentials (the password holds quotes, backslashes, a semicolon, braces and a space)
    Add-Case 'auth: encrypted password' $emptyTarget "DECLARE @p nvarchar(4000)=dbo.EncryptString('$sqlPassword'); $transfer $sourceLogin, @sourcePasswordSecure=@p, $table, $($target.Replace('@isTargetTrusted=1', "@targetUser='FWIT_login', @targetPasswordSecure=@p")), @loadMode='Append'" $same
    Add-Case 'auth: secret reference' $emptyTarget "$transfer $sourceLogin, @sourcePasswordSecure='{secret:file:fwit}', $table, $($target.Replace('@isTargetTrusted=1', "@targetUser='FWIT_login', @targetPasswordSecure='{secret:file:fwit}'")), @loadMode='Append', @settingsFile='$WorkDir\settings.json'" $same
    Add-Case 'auth: secret in an encrypted connection string' $emptyTarget "DECLARE @cs nvarchar(4000)=dbo.EncryptString('Server=$ServerInstance;Database=FWIT_src;User ID=FWIT_login;Password={secret:file:fwit};TrustServerCertificate=True'); $transfer @sourceConnectionType='mssql', @sourceConnectStringSecure=@cs, @query='SELECT * FROM dbo.src', $target, @loadMode='Append', @settingsFile='$WorkDir\settings.json'" $same
    Add-Case 'auth: secret reference, adbc' $emptyTarget "$transfer $($sourceLogin.Replace("'mssql'", "'adbc_mssql'")), @sourcePasswordSecure='{secret:file:fwit}', $table, $targetAdbc, @loadMode='Append', @settingsFile='$WorkDir\settings.json'" $same

    # Passwords and connection strings encrypted with a key of the server
    $byCertificate = "DECLARE @p nvarchar(4000)=dbo.EncryptStringWithKey(N'$sqlPassword', N'Certificate', N'FWIT_cert');"
    $byKey = "DECLARE @p nvarchar(4000)=dbo.EncryptStringWithKey(N'$sqlPassword', N'AsymKey', N'FWIT_key');"
    $connectionPassword = $sqlPassword.Replace('"', '""')
    $targetLogin = $target.Replace('@isTargetTrusted=1', "@targetUser='FWIT_login', @targetPasswordSecure=@p")
    Add-Case 'keys: certificate' $emptyTarget "$byCertificate $transfer $sourceLogin, @sourcePasswordSecure=@p, $table, $targetLogin, @loadMode='Append'" $same
    Add-Case 'keys: asymmetric key, adbc' $emptyTarget "$byKey $transfer $($sourceLogin.Replace("'mssql'", "'adbc_mssql'")), @sourcePasswordSecure=@p, $table, $($targetLogin.Replace("'msbulk'", "'adbc_mssql'")), @loadMode='Append'" $same
    Add-Case 'keys: certificate, called by a member' $emptyTarget "EXECUTE AS USER='FWIT_member'; $byCertificate $transfer $sourceLogin, @sourcePasswordSecure=@p, $table, $targetLogin, @loadMode='Append', @debug=1; REVERT;" $same
    Add-Case 'keys: connection string' $emptyTarget "DECLARE @cs nvarchar(4000)=dbo.EncryptStringWithKey(N'Server=$ServerInstance;Database=FWIT_src;User ID=FWIT_login;Password=""$connectionPassword"";TrustServerCertificate=True', N'Certificate', N'FWIT_cert'); $transfer @sourceConnectionType='mssql', @sourceConnectStringSecure=@cs, @query='SELECT * FROM dbo.src', $target, @loadMode='Append', @debug=1" $same
    Add-Case 'keys: directory not allowed' '' "$($transfer.Replace($FastTransferDir, "$WorkDir\..")) $sourceNative, $table, $target, @loadMode='Append'" 'SELECT 1' 'is not allowed'

    # ADBC
    foreach ($method in "'None'", "'RangeId', @distributeKeyColumn='id'", "'Ntile', @distributeKeyColumn='id'", "'Physical'", "'Timepartition', @distributeKeyColumn='(d,year,month)'") {
        Add-Case "adbc: $method" $emptyTarget "$transfer $sourceAdbc, $table, $targetAdbc, @loadMode='Append', @method=$method, @degree=3" $same
    }
    Add-Case 'adbc: DBPartition' $emptyTarget "$transfer $sourceAdbc, $partitioned, $targetAdbc, @loadMode='Append', @method='DBPartition', @degree=3" $same
    Add-Case 'adbc: Create' '' "$transfer $sourceAdbc, $table, $targetAdbc, @loadMode='Create'" $same

    # Backups
    Add-Case 'backup: full' '' "$transfer $sourceBackup, @sourceDatabase='full.bak', @sourceSchema='dbo', @sourceTable='orders', $targetAdbc, @loadMode='Create'" (Get-RowCount 5000)
    Add-Case 'backup: full + differential, Physical' '' "$transfer $sourceBackup, @sourceDatabase='full.bak;diff.bak', @sourceSchema='dbo', @sourceTable='orders', $targetAdbc, @loadMode='Create', @method='Physical', @degree=2" (Get-RowCount 5100)
    Add-Case 'backup: full + log, point in time' '' "$transfer $sourceBackup, @sourceDatabase='full.bak;log.trn', @query='SELECT * FROM dbo.orders ASOF(ts:$pointInTime)', $targetAdbc, @loadMode='Create'" "SELECT CASE WHEN COUNT(*)=5050 AND MIN(id)=51 THEN 1 ELSE 0 END FROM FWIT_tgt.dbo.[@T]"
    Add-Case 'backup: full + log, end of the log' '' "$transfer $sourceBackup, @sourceDatabase='full.bak;log.trn', @sourceSchema='dbo', @sourceTable='orders', $targetAdbc, @loadMode='Create'" "SELECT CASE WHEN COUNT(*)=1100 AND MIN(id)=4001 THEN 1 ELSE 0 END FROM FWIT_tgt.dbo.[@T]"

    # Files and DuckDB
    Add-Case 'duckdb: csv, Create best' '' "$transfer @sourceConnectionType='duckdbstream', @sourceServer=':memory:', @query='SELECT * FROM read_csv(''$WorkDir\in.csv'')', $target, @loadMode='Create', @inferDataType='best'" (Get-RowCount 3)
    # (FastTransfer 1.3 has no binary type for a DuckDB target)
    $duckdb = "$WorkDir\out\@T.duckdb"
    Add-Case 'duckdb: file target, then source' "SELECT TOP 0 id, label, amount, d, country INTO FWIT_tgt.dbo.[@T] FROM FWIT_src.dbo.src UNION ALL SELECT TOP 0 id, label, amount, d, country FROM FWIT_src.dbo.src;" "$transfer $sourceNative, @query='SELECT id, label, amount, d, country FROM dbo.src', @targetConnectionType='duckdb', @targetServer='$duckdb', @targetSchema='main', @targetTable='src', @loadMode='Create'; $transfer @sourceConnectionType='duckdb', @sourceServer='$duckdb', @query='SELECT * FROM main.src', $target, @loadMode='Append'" (Get-SameRows '1=1' 'id, label, amount, d, country')

    # FastBCP: export, then import of the files with FastTransfer
    $import = "$transfer @sourceConnectionType='duckdbstream', @sourceServer=':memory:', $target, @mapmethod='Name', @loadMode='Append', @query="
    $columns = 'id, label, amount, d, country'
    $exportTable = "@sourceschema='dbo', @sourcetable='src'"
    $partialTarget = "SELECT TOP 0 $columns INTO FWIT_tgt.dbo.[@T] FROM FWIT_src.dbo.src UNION ALL SELECT TOP 0 $columns FROM FWIT_src.dbo.src;"
    $sameColumns = Get-SameRows '1=1' $columns
    Add-Case 'fastbcp: parquet' $partialTarget "$export $exportTable, @outputFile='@T.parquet', @outputDirectory='$WorkDir\out\'; $import'SELECT $columns FROM read_parquet(''$WorkDir\out\@T.parquet'')'" $sameColumns
    foreach ($method in "'RangeId', @distributeKeyColumn='id'", "'Physical'", "'Ntile', @distributeKeyColumn='id'") {
        Add-Case "fastbcp: parquet, $method" $partialTarget "$export $exportTable, @outputFile='@T.parquet', @outputDirectory='$WorkDir\out\@T', @method=$method, @degree=3; $import'SELECT $columns FROM read_parquet(''$WorkDir\out\@T\*.parquet'')'" $sameColumns
    }
    Add-Case 'fastbcp: csv, merged, quotes' $partialTarget "$export @query='SELECT ""id"", ""label"", ""amount"", ""d"", ""country"" FROM ""dbo"".""src""', @outputFile='@T.csv', @outputDirectory='$WorkDir\out\', @delimiter='|', @usequotes=1, @decimalSeparator='.', @dateformat='yyyy-MM-dd', @method='RangeId', @distributeKeyColumn='id', @degree=3, @mergeDistributedFile=1; $import'SELECT * FROM read_csv(''$WorkDir\out\@T.csv'', delim=''|'', quote=''""'', header=true)'" $sameColumns
    Add-Case 'fastbcp: json' $partialTarget "$export @query='SELECT id, label, amount, d, country FROM dbo.src', @outputFile='@T.json', @outputDirectory='$WorkDir\out'; $import'SELECT id, label, amount, CAST(d AS DATE) d, country FROM read_json(''$WorkDir\out\@T.json'')'" $sameColumns
    Add-Case 'fastbcp: encrypted password' $partialTarget "DECLARE @p nvarchar(4000)=dbo.EncryptString('$sqlPassword'); $($export.Replace('@isTrusted=1', "@sourceuser='FWIT_login', @sourcepasswordSecure=@p")) $exportTable, @outputFile='@T.parquet', @outputDirectory='$WorkDir\out'; $import'SELECT $columns FROM read_parquet(''$WorkDir\out\@T.parquet'')'" $sameColumns
    Add-Case 'fastbcp: backup_mssql' '' "EXEC dbo.xp_RunFastBCP_secure @fastBCPDir='$FastBCPDir', @nobanner=1, @connectionType='backup_mssql', @sourceserver='$WorkDir\bak\', @sourcedatabase='full.bak;diff.bak', @sourceschema='dbo', @sourcetable='orders', @outputFile='@T.parquet', @outputDirectory='$WorkDir\out'; $($import.Replace("'Append'", "'Create'"))'SELECT * FROM read_parquet(''$WorkDir\out\@T.parquet'')'" (Get-RowCount 5100)

    # Result set, roles, errors
    $resultTable = "DECLARE @r TABLE (db nvarchar(128), s nvarchar(128), t nvarchar(128), nrows bigint, ncols int, ncells bigint, ms bigint, st int, err nvarchar(max));"
    Add-Case 'result set: INSERT ... EXEC' $emptyTarget "$resultTable INSERT @r $transfer $sourceNative, $table, $target, @loadMode='Append', @loglevel='debug'; IF NOT EXISTS (SELECT 1 FROM @r WHERE db='FWIT_tgt' AND t='@T' AND nrows=60000 AND ncols=9 AND ncells=540000 AND ms>0 AND st=0) THROW 50000, 'unexpected metrics', 1" $same
    Add-Case 'role: member can run' $emptyTarget "EXECUTE AS USER='FWIT_member'; $transfer $sourceNative, $table, $target, @loadMode='Append'; REVERT" $same
    Add-Case 'role: another user cannot run' '' "EXECUTE AS USER='FWIT_other'; $transfer $sourceNative, $table, $target, @loadMode='Append'" 'SELECT 1' 'permission was denied'
    Add-Case 'error: missing source table, seen by TRY CATCH' $emptyTarget "DECLARE @caught int=0; BEGIN TRY $transfer $sourceNative, @sourceSchema='dbo', @sourceTable='missing', $target, @loadMode='Append' END TRY BEGIN CATCH SET @caught=1 END CATCH; IF @caught=0 THROW 50000, 'no error raised', 1" (Get-RowCount 0)
    Add-Case 'error: wrong password' $emptyTarget "DECLARE @p nvarchar(4000)=dbo.EncryptString('wrong'); $transfer $sourceLogin, @sourcePasswordSecure=@p, $table, $target, @loadMode='Truncate'" (Get-RowCount 0) 'exit code'
    Add-Case 'fastbcp: certificate' $partialTarget "$byCertificate $($export.Replace('@isTrusted=1', "@sourceuser='FWIT_login', @sourcepasswordSecure=@p")) $exportTable, @outputFile='@T.parquet', @outputDirectory='$WorkDir\out', @debug=1; $import'SELECT $columns FROM read_parquet(''$WorkDir\out\@T.parquet'')'" $sameColumns
    Add-Case 'fastbcp: secret reference' $partialTarget "$($export.Replace('@isTrusted=1', "@sourceuser='FWIT_login', @sourcepasswordSecure='{secret:file:fwit}', @settingsfile='$WorkDir\settings.json'")) $exportTable, @outputFile='@T.parquet', @outputDirectory='$WorkDir\out'; $import'SELECT $columns FROM read_parquet(''$WorkDir\out\@T.parquet'')'" $sameColumns
    Add-Case 'error: binary not found' '' "$($transfer.Replace($FastTransferDir, "$WorkDir\none")) $sourceNative, $table, $target, @loadMode='Append'" 'SELECT 1' 'Error invoking FastTransfer'
    Add-Case 'error: query of 4000 characters' '' "DECLARE @q nvarchar(max)=N'SELECT * FROM dbo.src WHERE id<=10 /*'+REPLICATE(CAST(N'x' AS nvarchar(max)),5000)+N'*/'; $transfer $sourceNative, @query=@q, $target, @loadMode='Append'" 'SELECT 1' 'query is limited to 3999 characters'
    Add-Case 'error: adbc with a native type' "$emptyTarget INSERT FWIT_tgt.dbo.[@T] SELECT * FROM FWIT_src.dbo.src WHERE id<=10;" "$transfer $sourceAdbc, $table, $target, @loadMode='Truncate'" (Get-RowCount 10) 'exit code'
    Add-Case 'error: load mode Replace' '' "$transfer $sourceNative, $table, $target, @loadMode='Replace'" 'SELECT 1' 'Invalid loadmode'
    Add-Case 'error: not an encrypted value' '' "$transfer $sourceLogin, @sourcePasswordSecure='clear text', $table, $target, @loadMode='Append'" 'SELECT 1' 'cannot be decrypted'
    Add-Case 'debug: long messages, secrets hidden' $emptyTarget "DECLARE @p nvarchar(4000)=dbo.EncryptString('$sqlPassword'), @q nvarchar(4000)=N'SELECT * FROM dbo.src /*'+REPLICATE(N'x',3900)+N'*/'; $transfer $sourceLogin, @sourcePasswordSecure=@p, @query=@q, $target, @loadMode='Append', @debug=1, @loglevel='debug'" $same

    # ---------------------------------------------------------------------
    # Run
    # ---------------------------------------------------------------------
    $worker = {
        param($Case, $ConnectionString, $Password)
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $messages = New-Object Text.StringBuilder
        $connection = New-Object System.Data.SqlClient.SqlConnection($ConnectionString + 'FastWrappers-TSQL')
        $problem = ''
        try {
            $connection.Open()
            $connection.add_InfoMessage({ param($o, $e) [void]$messages.Append($e.Message) }.GetNewClosure())
            if ($Case.Setup) { $c = $connection.CreateCommand(); $c.CommandText = $Case.Setup; [void]$c.ExecuteNonQuery() }
            $callError = ''; $details = ''
            $c = $connection.CreateCommand(); $c.CommandText = $Case.Call; $c.CommandTimeout = 90
            try {
                $reader = $c.ExecuteReader()
                do { while ($reader.Read()) { for ($i = 0; $i -lt $reader.FieldCount; $i++) { if ($reader.GetName($i) -eq 'StdErr') { $details += $reader.GetValue($i) } } } } while ($reader.NextResult())
                $reader.Close()
            }
            catch { $callError = $_.Exception.InnerException.Message; if (-not $callError) { $callError = $_.Exception.Message }; if ($reader) { $reader.Close() } }
            if ($Case.ExpectedError) { if ($callError -notlike "*$($Case.ExpectedError)*") { $problem = "expected error '$($Case.ExpectedError)', got '$callError'" } }
            elseif ($callError) {
                # The errors logged by the CLI say more than the CLR stack trace
                $logged = @("$details$messages" -split "`r?`n" | Where-Object { $_ -match '-\|-\s*ERR|FATAL|xception :' }) -join "`n         "
                $problem = if ($logged) { $logged } else { $callError }
            }
            if (-not $problem) {
                $connection.Close(); $connection.Open()
                $c = $connection.CreateCommand(); $c.CommandText = $Case.Check; $c.CommandTimeout = 60
                if ([int]$c.ExecuteScalar() -ne 1) { $problem = 'the target rows are not the expected ones' }
            }
            if (("$messages$callError$details").Contains($Password)) { $problem = "PASSWORD VISIBLE in the messages. $problem".Replace($Password, '<password>') }
        }
        catch { $problem = "test error: $($_.Exception.Message)" }
        finally { $connection.Close() }
        [pscustomobject]@{ Name = $Case.Name; Problem = $problem; Seconds = [Math]::Round($watch.Elapsed.TotalSeconds, 1) }
    }
    $pool = [runspacefactory]::CreateRunspacePool(1, $Parallel); $pool.Open()
    $running = foreach ($case in $script:cases) {
        $shell = [powershell]::Create().AddScript($worker).AddArgument($case).AddArgument($ConnectionString).AddArgument($password)
        $shell.RunspacePool = $pool
        [pscustomobject]@{ Shell = $shell; Handle = $shell.BeginInvoke() }
    }
    $results = @(foreach ($item in $running) { $item.Shell.EndInvoke($item.Handle); $item.Shell.Dispose() })
    $pool.Close()

    # Cancellation: the statement of the FastTransfer process must be gone after the timeout of the client
    if ('cancel: the process is stopped' -match $Only) {
        $marker = 'FWIT_CANCEL_' + [guid]::NewGuid().ToString('N')
        $isRunning = "SELECT COUNT(*) FROM sys.dm_exec_requests r CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) t JOIN sys.dm_exec_sessions s ON s.session_id=r.session_id WHERE t.text LIKE '%$marker%' AND s.program_name LIKE '%FastTransfer%' AND r.session_id<>@@SPID"
        $connection = New-Object System.Data.SqlClient.SqlConnection($ConnectionString + 'FastWrappers-TSQL'); $connection.Open()
        $command = $connection.CreateCommand(); $command.CommandTimeout = 60
        Invoke-Sql "SELECT TOP 0 CAST(0 AS bigint) n INTO FWIT_tgt.dbo.t_cancel" | Out-Null
        $command.CommandText = "$transfer $sourceNative, @query='SELECT COUNT_BIG(*) n FROM dbo.src a CROSS JOIN dbo.src b CROSS JOIN dbo.src c WHERE a.f+b.f+c.f<0 /*$marker*/', $($target.Replace('@T', 't_cancel')), @loadMode='Append'"
        $async = $command.BeginExecuteNonQuery()
        $before = 0; for ($i = 0; $i -lt 40 -and $before -eq 0; $i++) { Start-Sleep -Milliseconds 250; $before = Invoke-Sql $isRunning }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $command.Cancel(); try { [void]$command.EndExecuteNonQuery($async) } catch { }
        $after = 1; for ($i = 0; $i -lt 20 -and $after -ne 0; $i++) { Start-Sleep -Milliseconds 250; $after = Invoke-Sql $isRunning }
        $connection.Close()
        $problem = if ($before -lt 1) { 'the transfer did not start' } elseif ($after -ne 0) { 'the FastTransfer query still runs after the cancel' } else { '' }
        $results += [pscustomobject]@{ Name = 'cancel: the process is stopped'; Problem = $problem; Seconds = [Math]::Round($watch.Elapsed.TotalSeconds, 1) }
    }

    foreach ($result in $results) {
        if ($result.Problem) { Write-Host "[FAILED] $($result.Name) ($($result.Seconds) s)`n         $($result.Problem.Substring(0, [Math]::Min(1500, $result.Problem.Length)))" }
        else { Write-Host "[OK] $($result.Name) ($($result.Seconds) s)" }
    }
    $failed = @($results | Where-Object { $_.Problem }).Count
    Write-Host "`n$($results.Count - $failed) of $($results.Count) cases passed"
}
finally {
    if (-not $KeepObjects) { Remove-TestObjects }
}
if ($failed) { exit 1 }
