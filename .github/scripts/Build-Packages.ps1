<#
.SYNOPSIS
    Builds and validates the FastWrappers-TSQL packages (.dacpac, .bak, replayable .sql and trust script).

.DESCRIPTION
    Expects the project to be built. Run it on a dedicated SQL Server instance (LocalDB in CI):
    the script stops if the database already exists, and it enables CLR on the instance.
    Any failed check stops the script with a non-zero exit code, so that a release is never
    published with a missing or broken package.

.EXAMPLE
    powershell -File .github\scripts\Build-Packages.ps1 -ServerInstance "(localdb)\FWTest" -SqlPackage SqlPackage.exe -OutputDir C:\temp\pkg -MaxDatabaseVersion 0
#>
param(
    [Parameter(Mandatory = $true)][string]$ServerInstance,
    [Parameter(Mandatory = $true)][string]$SqlPackage,
    [string]$OutputDir = 'release',
    [string]$BuildDir = 'bin\Output',
    # Git tag being released (e.g. v1.2.0 or 1.2.0). Must match the version of the code when provided.
    [string]$Tag = '',
    # Highest database version allowed in the .bak: 904 = SQL Server 2019. 0 disables the check.
    [int]$MaxDatabaseVersion = 904,
    # Publisher expected in the Authenticode signature of the assembly. Empty: an unsigned assembly is accepted.
    [string]$Publisher = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$DatabaseName = 'FastWrappers-TSQL'
$RestoreTestDatabase = 'FastWrappers-TSQL_RestoreTest'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

function Write-Step([string]$Message) { Write-Host "`n=== $Message" }

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "CHECK FAILED: $Message" }
    Write-Host "[OK] $Message"
}

# Runs a script made of batches separated by GO, on a single connection. SQL errors stop the script.
function Invoke-Sql([string]$Sql, [string]$Database = 'master') {
    $connection = New-Object System.Data.SqlClient.SqlConnection(
        "Server=$ServerInstance;Database=$Database;Integrated Security=True;TrustServerCertificate=True;Connect Timeout=60;Pooling=False")
    $connection.Open()
    try {
        foreach ($batch in [regex]::Split($Sql, '(?im)^\s*GO\s*$')) {
            if ([string]::IsNullOrWhiteSpace($batch)) { continue }
            $command = $connection.CreateCommand()
            $command.CommandText = $batch
            $command.CommandTimeout = 600
            [void]$command.ExecuteNonQuery()
        }
    }
    finally { $connection.Close() }
}

function Get-SqlScalar([string]$Sql, [string]$Database = 'master') {
    $connection = New-Object System.Data.SqlClient.SqlConnection(
        "Server=$ServerInstance;Database=$Database;Integrated Security=True;TrustServerCertificate=True;Connect Timeout=60;Pooling=False")
    $connection.Open()
    try {
        $command = $connection.CreateCommand()
        $command.CommandText = $Sql
        $command.CommandTimeout = 600
        return $command.ExecuteScalar()
    }
    finally { $connection.Close() }
}

# Drops the databases created by this script, so that it can run again on the same instance
# and that deleting a LocalDB instance does not leave orphan database files behind.
$script:CreatedDatabases = $false
function Remove-CreatedDatabases {
    if ($script:CreatedDatabases) {
        Invoke-Sql "DROP DATABASE IF EXISTS [$RestoreTestDatabase]; DROP DATABASE IF EXISTS [$DatabaseName];"
        $script:CreatedDatabases = $false
    }
}
trap {
    try { Remove-CreatedDatabases } catch { Write-Warning "Cleanup failed: $_" }
    break
}

# Removes the trust of the hash, and restarts the database so that the assembly is not kept loaded
function Remove-TrustedHash([string]$Database) {
    Invoke-Sql @"
DECLARE @hash varbinary(64) = 0x$dllHash;
IF EXISTS (SELECT * FROM sys.trusted_assemblies WHERE [hash] = @hash) EXEC sys.sp_drop_trusted_assembly @hash = @hash;
ALTER DATABASE [$Database] SET OFFLINE WITH ROLLBACK IMMEDIATE;
ALTER DATABASE [$Database] SET ONLINE;
"@
}

function Test-Installation([string]$Label, [string]$Database = $DatabaseName) {
    Assert-True ((Get-SqlScalar "SELECT CAST(is_trustworthy_on AS int) FROM sys.databases WHERE name = N'$Database'") -eq 0) "${Label}: TRUSTWORTHY is OFF"
    $assemblyName = Get-SqlScalar "SELECT clr_name FROM sys.assemblies WHERE name = 'FastWrappers_TSQL'" $Database
    Assert-True ($assemblyName -like "*version=$AssemblyVersion,*") "${Label}: assembly version is $AssemblyVersion"
    foreach ($procedure in 'xp_RunFastTransfer_secure', 'xp_RunFastBCP_secure') {
        $exists = Get-SqlScalar "SELECT COUNT(*) FROM sys.objects WHERE object_id = OBJECT_ID('dbo.$procedure') AND type = 'PC'" $Database
        Assert-True ($exists -eq 1) "${Label}: $procedure exists"
    }
    $encrypted = Get-SqlScalar "SELECT dbo.EncryptString(N'test')" $Database
    Assert-True (-not [string]::IsNullOrEmpty("$encrypted")) "${Label}: the CLR function dbo.EncryptString runs"
    # These run as FastWrappers_KeyReader: they reach the keys, then the list of directories and the start of the program
    Assert-SqlError "SELECT dbo.EncryptStringWithKey(N'x', N'Certificate', N'missing')" "certificate 'missing' does not exist" "${Label}: dbo.EncryptStringWithKey reads the keys" $Database
    Assert-SqlError "EXEC dbo.xp_RunFastTransfer_secure @fastTransferDir='C:\none', @sourceConnectionType='mssql', @sourceServer='s', @isSourceTrusted=1, @sourceDatabase='d', @query='q', @targetConnectionType='msbulk', @targetServer='t', @isTargetTrusted=1, @targetDatabase='d', @targetSchema='s', @targetTable='t', @loadMode='Append'" 'Error invoking FastTransfer' "${Label}: xp_RunFastTransfer_secure starts the program" $Database
    Assert-SqlError "EXEC dbo.xp_RunFastBCP_secure @fastBCPDir='C:\none', @connectionType='mssql', @sourceserver='s', @isTrusted=1, @sourcedatabase='d', @query='q', @outputFile='f'" 'Error invoking FastBCP' "${Label}: xp_RunFastBCP_secure starts the program" $Database
}

# The definitions of the objects are written twice, for the .dacpac and for the .sql: they must be the same
# (not EncryptString: the one of the .dacpac is generated, with nvarchar(max))
function Get-Definitions {
    Get-SqlScalar @"
SELECT STRING_AGG(CAST(line AS nvarchar(max)), CHAR(10)) WITHIN GROUP (ORDER BY line) FROM (
    SELECT line = o.name COLLATE Latin1_General_BIN2 + N'|' + p.name COLLATE Latin1_General_BIN2 + N'|' + TYPE_NAME(p.user_type_id) COLLATE Latin1_General_BIN2 + N'|' + CAST(p.max_length AS nvarchar(10)) + N'|' + CAST(p.parameter_id AS nvarchar(10)) + N'|' + ISNULL(CAST(p.default_value AS nvarchar(400)) COLLATE Latin1_General_BIN2, N'')
    FROM sys.parameters p JOIN sys.objects o ON o.object_id = p.object_id WHERE o.name IN ('xp_RunFastTransfer_secure', 'xp_RunFastBCP_secure', 'EncryptStringWithKey', 'CreateEncryptionCertificate')
    UNION ALL SELECT o.name COLLATE Latin1_General_BIN2 + N'|' + am.assembly_method COLLATE Latin1_General_BIN2 + N'|' + ISNULL(USER_NAME(am.execute_as_principal_id) COLLATE Latin1_General_BIN2, N'caller')
    FROM sys.assembly_modules am JOIN sys.objects o ON o.object_id = am.object_id WHERE o.name LIKE 'xp[_]%' OR o.name = 'EncryptStringWithKey'
    UNION ALL SELECT SUBSTRING(definition, CHARINDEX(N'PROCEDURE', definition), 100000) COLLATE Latin1_General_BIN2 FROM sys.sql_modules WHERE object_id = OBJECT_ID('dbo.CreateEncryptionCertificate')
    UNION ALL SELECT name COLLATE Latin1_General_BIN2 + N'|' + TYPE_NAME(user_type_id) COLLATE Latin1_General_BIN2 + N'|' + CAST(max_length AS nvarchar(10)) FROM sys.columns WHERE object_id = OBJECT_ID('dbo.AllowedDirectories')
    UNION ALL SELECT name COLLATE Latin1_General_BIN2 + N'|' + definition COLLATE Latin1_General_BIN2 FROM sys.check_constraints WHERE parent_object_id = OBJECT_ID('dbo.AllowedDirectories')
    UNION ALL SELECT USER_NAME(grantee_principal_id) COLLATE Latin1_General_BIN2 + N'|' + permission_name COLLATE Latin1_General_BIN2 + N'|' + OBJECT_NAME(major_id) COLLATE Latin1_General_BIN2 FROM sys.database_permissions WHERE class = 1 AND major_id > 0 AND OBJECT_NAME(major_id) <> 'EncryptString'
) d
"@ $DatabaseName
}

function Assert-SqlError([string]$Sql, [string]$Expected, [string]$Message, [string]$Database = $DatabaseName) {
    $problem = 'no error'
    try { Invoke-Sql $Sql $Database } catch { $problem = $_.Exception.ToString() }
    if (-not $problem.Contains($Expected)) { Write-Host $problem }
    Assert-True ($problem.Contains($Expected)) $Message
}

# Programs that write what they receive (arguments, then the variables of the passwords) next to them
function New-FakeCli([string]$Directory, [string]$Name, [string]$FileVersion) {
    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    $source = @"
using System; using System.IO; using System.Collections;
[assembly: System.Reflection.AssemblyFileVersion("$FileVersion")]
public static class P$([guid]::NewGuid().ToString('N')) {
    public static int Main(string[] args) {
        using (var w = new StreamWriter(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "received.txt"))) {
            foreach (string a in args) w.WriteLine("arg " + a);
            foreach (DictionaryEntry v in Environment.GetEnvironmentVariables())
                if (((string)v.Key).StartsWith("FASTWRAPPERS_")) w.WriteLine("var " + v.Key + " " + v.Value);
        }
        return 0;
    }
}
"@
    Add-Type -TypeDefinition $source -OutputAssembly (Join-Path $Directory "$Name.exe") -OutputType ConsoleApplication
}

# Certificate of dbo.EncryptStringWithKey, allowed directories, and how the password reaches the program.
# Leaves the database with a certificate.
function Test-ServerKeys([string]$InstallSql) {
    $setting = "@MasterKeyPassword NVARCHAR(128) = N'<CHANGE_ME>'"
    $rebuild = '@RebuildCertificate BIT = 0'
    Assert-True ($InstallSql.Contains($setting) -and $InstallSql.Contains($rebuild)) 'keys: the .sql holds the settings of the certificate'
    $thumbprint = "SELECT CONVERT(varchar(100), thumbprint, 1) FROM sys.certificates WHERE name = 'FastWrappersCert'"
    Assert-True ($null -eq (Get-SqlScalar $thumbprint $DatabaseName)) 'keys: no certificate while the password is not changed'
    Assert-SqlError "SELECT dbo.EncryptStringWithKey(N'x', DEFAULT, DEFAULT)" 'does not exist in this database' 'keys: without a certificate, the function says so'

    # The same text everywhere, as "replace all" does
    $masterKeyPassword = "Tmp'1-" + [guid]::NewGuid()
    $withPassword = $InstallSql.Replace('<CHANGE_ME>', $masterKeyPassword.Replace("'", "''"))
    Invoke-Sql $withPassword
    $first = Get-SqlScalar $thumbprint $DatabaseName
    Assert-True ($null -ne $first) 'keys: the .sql creates the certificate'
    Invoke-Sql $withPassword
    Invoke-Sql $InstallSql.Replace('<CHANGE_ME>', 'Another-Password-1')
    Invoke-Sql $InstallSql
    Assert-True ((Get-SqlScalar $thumbprint $DatabaseName) -eq $first) 'keys: an existing certificate is kept'

    $tools = Join-Path $OutputDir 'fake'
    New-FakeCli "$tools\new" 'FastTransfer' '1.2.0.0'
    New-FakeCli "$tools\old" 'FastTransfer' '1.1.6.0'
    New-FakeCli "$tools\bcp" 'FastBCP' '1.9.0.0'
    New-FakeCli "$tools-other" 'FastTransfer' '1.2.0.0'

    $secret = 'p"w\ {x};' + "'" + [char]0x20AC + '\'
    $quoted = $secret.Replace("'", "''")
    Invoke-Sql "CREATE USER [ci_key_member] WITHOUT LOGIN; ALTER ROLE [FastTransfer_Executor] ADD MEMBER [ci_key_member]; ALTER ROLE [FastBCP_Executor] ADD MEMBER [ci_key_member]; CREATE ASYMMETRIC KEY [ci key] WITH ALGORITHM = RSA_2048; GRANT CONTROL ON ASYMMETRIC KEY::[ci key] TO [FastWrappers_KeyReader];" $DatabaseName
    $asMember = "EXECUTE AS USER = 'ci_key_member'; DECLARE @p nvarchar(4000) = dbo.EncryptStringWithKey(N'$quoted', DEFAULT, DEFAULT), @k nvarchar(4000) = dbo.EncryptStringWithKey(N'$quoted', N'asymkey', N'ci key'), @old nvarchar(4000) = dbo.EncryptString(N'$quoted');"
    $target = "@targetConnectionType='msbulk', @targetServer='t', @targetDatabase='d', @targetUser='u', @targetSchema='s', @targetTable='t', @loadMode='Append'"
    $transfer = "EXEC dbo.xp_RunFastTransfer_secure @sourceConnectionType='mssql', @sourceServer='s', @sourceUser='u', @sourceDatabase='d', @query='q', $target, @fastTransferDir="

    Assert-SqlError "$asMember $transfer'$tools\new', @sourcePasswordSecure=@p, @targetPasswordSecure=@old" 'needs a list of allowed directories' 'keys: refused while the list of directories is empty'
    Invoke-Sql "$asMember $transfer'$tools\new', @sourcePasswordSecure=@old, @targetPasswordSecure=@old" $DatabaseName
    Assert-True (Test-Path "$tools\new\received.txt") 'keys: with an empty list, the values of dbo.EncryptString run as before'
    Remove-Item "$tools\new\received.txt"

    Invoke-Sql "INSERT dbo.AllowedDirectories VALUES (N'$tools')" $DatabaseName
    Invoke-Sql "$asMember $transfer'$tools\new', @sourcePasswordSecure=@p, @targetPasswordSecure=@k" $DatabaseName
    $received = [IO.File]::ReadAllLines("$tools\new\received.txt")
    Assert-True (@($received | Where-Object { $_ -match '^var FASTWRAPPERS_PASSWORD_[12] ' -and $_.EndsWith(" $secret") }).Count -eq 2) 'keys: the passwords (certificate, asymmetric key) reach FastTransfer 1.2 in variables of its process'
    Assert-True (@($received | Where-Object { $_ -like 'arg *' -and $_.Contains($secret) }).Count -eq 0 -and $received -contains 'arg {secret:env:FASTWRAPPERS_PASSWORD_2}') 'keys: and are not on its command line'
    Invoke-Sql "$asMember $transfer'$tools\old\FastTransfer.exe', @sourcePasswordSecure=@p, @targetPasswordSecure='{secret:file:x}'" $DatabaseName
    $received = [IO.File]::ReadAllLines("$tools\old\received.txt")
    Assert-True ($received -contains "arg $secret" -and $received -contains 'arg {secret:file:x}') 'keys: FastTransfer 1.1 receives the password as before, and a secret reference is not changed'
    $export = "EXEC dbo.xp_RunFastBCP_secure @connectionType='mssql', @sourcedatabase='d', @query='q', @outputFile='f', @fastBCPDir='$tools\bcp',"
    Invoke-Sql "$asMember $export @sourceserver='s', @sourceuser='u', @sourcepasswordSecure=@p" $DatabaseName
    Assert-True ([IO.File]::ReadAllLines("$tools\bcp\received.txt") -contains "var FASTWRAPPERS_PASSWORD_1 $secret") 'keys: the password reaches FastBCP 1.9 in a variable'

    foreach ($directory in "$tools-other", "$tools\..\fake-other", "$tools\new\..\..\fake-other\FastTransfer.exe") {
        Assert-SqlError "$asMember $transfer'$directory', @sourcePasswordSecure=@old, @targetPasswordSecure=@old" 'is not allowed' "keys: $($directory.Substring($OutputDir.Length + 1)) is refused"
    }
    Assert-True (-not (Test-Path "$tools-other\received.txt")) 'keys: the refused program did not start'
    Assert-SqlError "$asMember SELECT * FROM dbo.AllowedDirectories" 'permission was denied' 'keys: a member cannot read the list'
    Assert-SqlError "$asMember INSERT dbo.AllowedDirectories VALUES (N'C:\')" 'permission was denied' 'keys: a member cannot change the list'
    Assert-SqlError "$asMember EXEC dbo.CreateEncryptionCertificate @Rebuild=1" 'permission was denied' 'keys: a member cannot create the certificate again'
    Assert-SqlError "INSERT dbo.AllowedDirectories VALUES (N'tools')" 'CK_AllowedDirectories_FullPath' 'keys: a relative path is refused in the list'
    Invoke-Sql "CREATE TABLE dbo.ci_values (v varbinary(8000)); INSERT dbo.ci_values VALUES (ENCRYPTBYCERT(CERT_ID('FastWrappersCert'), N'x')); GRANT SELECT ON dbo.ci_values TO [ci_key_member];" $DatabaseName
    $decrypt = "SELECT COUNT(DECRYPTBYCERT(CERT_ID('FastWrappersCert'), v)) FROM dbo.ci_values"
    Assert-True ((Get-SqlScalar $decrypt $DatabaseName) -eq 1 -and (Get-SqlScalar "EXECUTE AS USER = 'ci_key_member'; $decrypt" $DatabaseName) -eq 0) 'keys: a member cannot decrypt with the certificate'

    # A long text, and values that were changed
    Assert-True ((Get-SqlScalar "SELECT LEN(dbo.EncryptStringWithKey(REPLICATE(N'x', 2500), DEFAULT, DEFAULT))" $DatabaseName) -lt 4000) 'keys: 2500 characters can be encrypted'
    Assert-SqlError "SELECT dbo.EncryptStringWithKey(REPLICATE(N'x', 3500), DEFAULT, DEFAULT)" 'too long' 'keys: a text too long is refused'
    Assert-SqlError "SELECT dbo.EncryptStringWithKey(N'x', N'SymKey', N'k')" 'Invalid encoderType' 'keys: an unknown type is refused'
    foreach ($change in "SET @p = LEFT(@p, LEN(@p) - 8)", "SET @p = STUFF(@p, LEN(@p) - 60, 1, CASE SUBSTRING(@p, LEN(@p) - 60, 1) WHEN 'A' THEN 'B' ELSE 'A' END)") {
        Assert-SqlError "$asMember $change; $transfer'$tools\new', @sourcePasswordSecure=@p, @targetPasswordSecure=@k" 'cannot be decrypted' 'keys: a changed value is refused'
    }

    # @RebuildCertificate = 1
    Invoke-Sql "SELECT dbo.EncryptStringWithKey(N'x', DEFAULT, DEFAULT) AS v INTO dbo.ci_before" $DatabaseName
    Invoke-Sql $InstallSql.Replace($rebuild, '@RebuildCertificate BIT = 1')
    Assert-True ((Get-SqlScalar $thumbprint $DatabaseName) -ne $first) 'keys: @RebuildCertificate = 1 creates the certificate again'
    Assert-True ((Get-SqlScalar 'SELECT COUNT(*) FROM dbo.AllowedDirectories' $DatabaseName) -eq 1) 'keys: the list of directories is kept'
    Assert-SqlError "DECLARE @p nvarchar(4000) = (SELECT v FROM dbo.ci_before); $transfer'$tools\new', @sourcePasswordSecure=@p, @targetPasswordSecure=@p" 'created again' 'keys: the previous values are then refused'
    Invoke-Sql "$asMember $transfer'$tools\new', @sourcePasswordSecure=@p, @targetPasswordSecure=@p" $DatabaseName
    Assert-True ([IO.File]::ReadAllLines("$tools\new\received.txt") -contains "var FASTWRAPPERS_PASSWORD_1 $secret") 'keys: the new values run'
    Remove-Item $tools, "$tools-other" -Recurse -Force
}

# ---------------------------------------------------------------------
Write-Step 'Check that the versions are aligned'
# ---------------------------------------------------------------------
$dllPath = Join-Path $BuildDir 'FastWrappers_TSQL.dll'
$dacpacPath = Join-Path $BuildDir 'FastWrappers_TSQL.dacpac'
Assert-True (Test-Path $dllPath) "$dllPath exists"
Assert-True (Test-Path $dacpacPath) "$dacpacPath exists"

$AssemblyVersion = (Get-Item $dllPath).VersionInfo.FileVersion
Assert-True ($AssemblyVersion -match '^\d+\.\d+\.\d+\.\d+$') "assembly version '$AssemblyVersion' has 4 parts"
$Version = ($AssemblyVersion -split '\.')[0..2] -join '.'
Write-Host "Version: $Version"

$escaped = [regex]::Escape($Version)
$expectations = @(
    @{ File = 'FastWrappers_TSQL.sqlproj';     Pattern = "<DacVersion>$([regex]::Escape($AssemblyVersion))</DacVersion>" },
    @{ File = 'FastWrappers-TSQL.sql';         Pattern = "FastWrappers-TSQL $escaped - Complete" },
    @{ File = 'FastWrappers-TSQL.sql';         Pattern = "Assembly v$escaped'" },
    @{ File = 'FastWrappers-TSQL.trust.sql';   Pattern = "FastWrappers-TSQL $escaped - Trust" },
    @{ File = 'FastWrappers-TSQL.trust.sql';   Pattern = "Assembly v$escaped'" },
    @{ File = 'xp_RunFastTransfer_secure.sql'; Pattern = "FastWrappers-TSQL $escaped," },
    @{ File = 'xp_RunFastBCP_secure.sql';      Pattern = "FastWrappers-TSQL $escaped," },
    @{ File = 'samples\samples.sql';           Pattern = "FastWrappers-TSQL $escaped " },
    @{ File = 'README.md';                     Pattern = "(?m)^\| $escaped \|" }
)
foreach ($expectation in $expectations) {
    $content = [IO.File]::ReadAllText((Join-Path $RepoRoot $expectation.File))
    Assert-True ($content -match $expectation.Pattern) "$($expectation.File) matches the version"
}
if ($Tag) {
    Assert-True (($Tag -replace '^v', '') -eq $Version) "tag '$Tag' matches the version $Version"
}

$signature = Get-AuthenticodeSignature $dllPath
$certificate = $signature.SignerCertificate
if ($Publisher) {
    Assert-True ($signature.Status -eq 'Valid') "the signature of the assembly is valid ($($signature.Status))"
    Assert-True ($certificate.Subject -match "O=$([regex]::Escape($Publisher))(,|$)") "the assembly is signed by $Publisher"
    Assert-True ($null -ne $signature.TimeStamperCertificate) 'the signature has a timestamp'
}
Write-Host "Signature: $(if ($certificate) { "$($certificate.Subject), valid until $($certificate.NotAfter.ToString('yyyy-MM-dd'))" } else { 'none' })"

# ---------------------------------------------------------------------
Write-Step 'Prepare the output directory'
# ---------------------------------------------------------------------
Write-Host "SQL Server version: $(Get-SqlScalar "SELECT SERVERPROPERTY('ProductVersion')")"
$existing = Get-SqlScalar "SELECT COUNT(*) FROM sys.databases WHERE name IN (N'$DatabaseName', N'$RestoreTestDatabase')"
Assert-True ($existing -eq 0) "no $DatabaseName database on $ServerInstance (the script needs a dedicated instance)"
$script:CreatedDatabases = $true

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$OutputDir = (Resolve-Path $OutputDir).Path
$outDacpac = Join-Path $OutputDir 'FastWrappers-TSQL.dacpac'
$outBak = Join-Path $OutputDir 'FastWrappers-TSQL.bak'
$outSql = Join-Path $OutputDir 'FastWrappers-TSQL.sql'
$outTrust = Join-Path $OutputDir 'FastWrappers-TSQL.trust.sql'
Remove-Item $outDacpac, $outBak, $outSql, $outTrust -ErrorAction SilentlyContinue
Copy-Item $dacpacPath $outDacpac

$dllBytes = [IO.File]::ReadAllBytes((Resolve-Path $dllPath).Path)
$sha512 = [Security.Cryptography.SHA512]::Create()
$dllHash = ([BitConverter]::ToString($sha512.ComputeHash($dllBytes))) -replace '-', ''

# ---------------------------------------------------------------------
Write-Step 'Create the trust script'
# ---------------------------------------------------------------------
$certificateHex = if ($certificate) { '0x' + ([BitConverter]::ToString($certificate.RawData) -replace '-', '') } else { 'NULL' }
$trustSql = [IO.File]::ReadAllText((Join-Path $RepoRoot 'FastWrappers-TSQL.trust.sql'))
Assert-True ($trustSql.Contains('__ASSEMBLY_HASH__') -and $trustSql.Contains('__PUBLISHER_CERTIFICATE__')) 'the trust template holds the placeholders'
$trustSql = $trustSql.Replace('__ASSEMBLY_HASH__', "0x$dllHash").Replace('__PUBLISHER_CERTIFICATE__', $certificateHex)
[IO.File]::WriteAllText($outTrust, $trustSql, (New-Object Text.UTF8Encoding($true)))

# ---------------------------------------------------------------------
Write-Step 'Deploy the .dacpac, after the trust script'
# ---------------------------------------------------------------------
Invoke-Sql $trustSql
& $SqlPackage /Action:Publish "/SourceFile:$outDacpac" "/TargetServerName:$ServerInstance" "/TargetDatabaseName:$DatabaseName" /TargetTrustServerCertificate:True /p:IncludeCompositeObjects=True
if ($LASTEXITCODE -ne 0) { throw "SqlPackage failed with exit code $LASTEXITCODE" }

$deployedHash = Get-SqlScalar "SELECT CONVERT(varchar(130), HASHBYTES('SHA2_512', af.content), 2) FROM sys.assembly_files af JOIN sys.assemblies a ON a.assembly_id = af.assembly_id WHERE a.name = 'FastWrappers_TSQL' AND af.file_id = 1" $DatabaseName
Assert-True ($deployedHash -eq $dllHash) 'the deployed assembly is the built assembly'
Test-Installation '.dacpac'
$dacpacDefinitions = Get-Definitions

# ---------------------------------------------------------------------
Write-Step 'Create the .bak'
# ---------------------------------------------------------------------
$databaseVersion = [int](Get-SqlScalar "SELECT DATABASEPROPERTYEX(N'$DatabaseName', 'Version')")
Write-Host "Database version: $databaseVersion"
if ($MaxDatabaseVersion -gt 0) {
    Assert-True ($databaseVersion -le $MaxDatabaseVersion) "database version $databaseVersion <= $MaxDatabaseVersion"
}
Invoke-Sql "BACKUP DATABASE [$DatabaseName] TO DISK = N'$outBak' WITH INIT"
Assert-True (Test-Path $outBak) 'the .bak exists'

# ---------------------------------------------------------------------
Write-Step 'Create the replayable .sql'
# ---------------------------------------------------------------------
$assemblyHex = '0x' + ([BitConverter]::ToString($dllBytes) -replace '-', '')
$template = [IO.File]::ReadAllText((Join-Path $RepoRoot 'FastWrappers-TSQL.sql'))
Assert-True ($template.Contains('__ASSEMBLY_FROM_0X__')) 'the template holds the assembly placeholder'
$installSql = $template.Replace('__ASSEMBLY_FROM_0X__', $assemblyHex)
[IO.File]::WriteAllText($outSql, $installSql, (New-Object Text.UTF8Encoding($true)))

# ---------------------------------------------------------------------
Write-Step 'Check that the .sql upgrades a .bak/.dacpac installation (with its generated procedures)'
# ---------------------------------------------------------------------
Invoke-Sql @"
CREATE USER [ci_member] WITHOUT LOGIN;
ALTER ROLE [FastBCP_Executor] ADD MEMBER [ci_member];
ALTER DATABASE CURRENT SET TRUSTWORTHY ON; -- as the .dacpac did before 1.3
"@ $DatabaseName
Invoke-Sql $installSql
Test-Installation 'upgrade'
Assert-True ((Get-SqlScalar "SELECT COUNT(*) FROM sys.objects WHERE name IN ('RunFastTransfer_Secure', 'RunFastBCP_Secure', 'EncryptWithKey')" $DatabaseName) -eq 0) 'the generated procedures and function are removed'

# ---------------------------------------------------------------------
Write-Step 'Check that the .sql can be replayed'
# ---------------------------------------------------------------------
Invoke-Sql $installSql
Test-Installation 'replay'
Assert-True ((Get-SqlScalar "SELECT COUNT(*) FROM sys.database_role_members WHERE member_principal_id = USER_ID('ci_member') AND role_principal_id = USER_ID('FastBCP_Executor')" $DatabaseName) -eq 1) 'replay: the members of the roles are kept'
foreach ($grant in @(
        @('xp_RunFastTransfer_secure', 'FastTransfer_Executor'),
        @('xp_RunFastBCP_secure', 'FastBCP_Executor'),
        @('EncryptString', 'FastTransfer_Executor'),
        @('EncryptString', 'FastBCP_Executor'),
        @('EncryptStringWithKey', 'FastTransfer_Executor'),
        @('EncryptStringWithKey', 'FastBCP_Executor'))) {
    $granted = Get-SqlScalar "SELECT COUNT(*) FROM sys.database_permissions WHERE major_id = OBJECT_ID('dbo.$($grant[0])') AND grantee_principal_id = USER_ID('$($grant[1])') AND permission_name = 'EXECUTE' AND state = 'G'" $DatabaseName
    Assert-True ($granted -eq 1) "replay: EXECUTE on $($grant[0]) is granted to $($grant[1])"
}
Assert-True ((Get-SqlScalar "SELECT COUNT(*) FROM sys.trusted_assemblies WHERE description = N'FastWrappers_TSQL Assembly v$Version'") -eq 1) 'replay: one trusted hash for this version'

# ---------------------------------------------------------------------
Write-Step 'Check that the .sql installs on a server without the database'
# ---------------------------------------------------------------------
Invoke-Sql "DROP DATABASE [$DatabaseName]"
Invoke-Sql $installSql
Test-Installation 'new installation'
$sqlDefinitions = Get-Definitions
if (($sqlDefinitions -replace '\s+', ' ') -ne ($dacpacDefinitions -replace '\s+', ' ')) { Compare-Object ($dacpacDefinitions -split "`n") ($sqlDefinitions -split "`n") | Format-Table -Wrap | Out-String | Write-Host }
Assert-True (($sqlDefinitions -replace '\s+', ' ') -eq ($dacpacDefinitions -replace '\s+', ' ')) 'the .sql and the .dacpac create the same objects'

# ---------------------------------------------------------------------
Write-Step 'Check the keys of the server and the allowed directories'
# ---------------------------------------------------------------------
Test-ServerKeys $installSql

# ---------------------------------------------------------------------
Write-Step 'Check that the .bak can be restored, with the logical file names of the README'
# ---------------------------------------------------------------------
$dataPath = Join-Path $OutputDir 'restore_test.mdf'
$logPath = Join-Path $OutputDir 'restore_test.ldf'
Invoke-Sql "RESTORE DATABASE [$RestoreTestDatabase] FROM DISK = N'$outBak' WITH MOVE N'$DatabaseName' TO N'$dataPath', MOVE N'${DatabaseName}_log' TO N'$logPath'"
Remove-TrustedHash $RestoreTestDatabase
$refused = $false
try { [void](Get-SqlScalar "SELECT dbo.EncryptString(N'test')" $RestoreTestDatabase) } catch { $refused = $true }
Assert-True $refused 'restored .bak: the assembly does not run before it is trusted'
Invoke-Sql $trustSql
Test-Installation 'restored .bak' $RestoreTestDatabase

if ($certificate) {
    $publisherOption = '@TrustPublisher BIT = 0'
    Assert-True ($trustSql.Contains($publisherOption)) 'the trust script holds the @TrustPublisher option'
    $trustPublisherSql = $trustSql.Replace($publisherOption, '@TrustPublisher BIT = 1')
    Invoke-Sql $trustPublisherSql
    Invoke-Sql $trustPublisherSql
    Remove-TrustedHash $RestoreTestDatabase
    Test-Installation 'restored .bak, publisher trusted and no hash' $RestoreTestDatabase
}

Write-Step 'Packages'
Remove-CreatedDatabases
Get-ChildItem $OutputDir -File | Format-Table Name, Length -AutoSize | Out-String | Write-Host
foreach ($file in $outDacpac, $outBak, $outSql, $outTrust) { Assert-True (Test-Path $file) "$(Split-Path $file -Leaf) is ready" }
