# FastWrappers-TSQL

**[Website: overview, installation guide and examples](https://arpe-io.github.io/FastWrappers-TSQL/)**

A project to wrap FastTransfer and FastBCP in a CLR assembly so that they can be called from T-SQL through CLR stored procedures.
As a reminder :
- **FastTransfer** is a CLI that allows import from files or transfer of data between databases using streaming and parallel mechanisms for high performance
- **FastBCP** is a CLI that allows export of data from databases to files (csv, tsv, json, bson, parquet, xlsx and binary, local or cloud storage) using streaming and parallel mechanisms for high performance

## Compatibility

| FastWrappers-TSQL | FastTransfer | FastBCP | SQL Server (.bak) | SQL Server (.sql) |
|---|---|---|---|---|
| 1.4.0 | 1.3.x (validated with 1.3.0) | 1.6 to 1.9, with the options of 1.6 (validated with 1.9.0) | 2019+ | 2017+ |
| 1.3.0 | 1.3.x (validated with 1.3.0) | 1.6 to 1.9, with the options of 1.6 (validated with 1.9.0) | 2019+ | 2017+ |
| 1.2.0 | 0.18.x (validated with 0.18.2) | 1.6.x (validated with 1.6.7) | 2019+ | 2017+ |
| 1.1.0 | 0.18.x | 1.4.x | 2019+ | 2017+ |

An older FastTransfer refuses the options it does not have (not tested with this release): `adbc_*` types and `@method = 'Physical'` need FastTransfer 1.0, `backup_*` sources and `@loadMode = 'Create'` 1.1, secret references 1.2, `adbc_informix` 1.3.

To check the version installed on a server: `SELECT clr_name FROM [FastWrappers-TSQL].sys.assemblies WHERE is_user_defined = 1;`. With `@debug = 1`, both procedures also print the wrapper version.

## Installation

Download the latest release from the [Releases page](https://github.com/arpe-io/FastWrappers-TSQL/releases). Each release provides 3 installation options, and a script that trusts the assembly for two of them.

The assembly is an `UNSAFE` one (it starts processes), so SQL Server must trust it. **`TRUSTWORTHY` is not needed and stays `OFF`** with the 3 options. From 1.3.0, the assembly is also signed by Architecture & Performance (Authenticode, SSL.com).

### Installation Methods

#### 1. **FastWrappers-TSQL.bak**
SQL Server Backup file - **Requires SQL Server 2019 or higher**

✅ **Fastest installation method**  
✅ **Pre-configured database with all objects**

⚠️ **Run `FastWrappers-TSQL.trust.sql` after the restore**: it enables CLR and trusts the assembly (see [Trusting the assembly](#trusting-the-assembly))

**Installation:**
```sql
-- Restore the database
RESTORE DATABASE [FastWrappers-TSQL] 
FROM DISK = 'C:\path\to\FastWrappers-TSQL.bak' 
WITH MOVE 'FastWrappers-TSQL' TO 'C:\path\to\FastWrappers-TSQL.mdf',
     MOVE 'FastWrappers-TSQL_log' TO 'C:\path\to\FastWrappers-TSQL_log.ldf';
GO
```
```powershell
sqlcmd -S YourServer -b -i FastWrappers-TSQL.trust.sql
```

#### 2. **FastWrappers-TSQL.sql** (Recommended)
Self-contained SQL script - **Compatible with SQL Server 2017 or higher** (`sp_add_trusted_assembly` is required)

✅ **Complete installation in a single script**  
✅ **Includes database creation, CLR activation, trusted assembly configuration, and all objects**  
✅ **No post-installation configuration needed**  
✅ **Can be run again to upgrade an existing installation**

**Installation:**
```sql
-- Simply execute the script in SSMS or using sqlcmd
sqlcmd -S YourServer -i FastWrappers-TSQL.sql
```

**What's included:**
- Database creation with proper settings (an existing `FastWrappers-TSQL` database is kept unless `@AllowDatabaseDrop = 1` is set at the top of the script)
- CLR integration enabled
- Assembly registration with `sp_add_trusted_assembly` (secure method)
- All stored procedures and functions
- Security roles (FastTransfer_Executor, FastBCP_Executor)
- A certificate to encrypt the passwords, if you set its password at the top of the script ([how](#passwords-encrypted-with-a-key-of-the-server))

#### 3. **FastWrappers-TSQL.dacpac** (for Visual Studio or SqlPackage deployments)
Data-tier package - **Compatible with SQL Server 2017 or higher**

⚠️ **Run `FastWrappers-TSQL.trust.sql` before the deployment**: it enables CLR and trusts the assembly (see [Trusting the assembly](#trusting-the-assembly)). Without it, the deployment fails with error 10327 (the assembly is not trusted).

**Installation:**
```powershell
sqlcmd -S YourServer -b -i FastWrappers-TSQL.trust.sql
SqlPackage /Action:Publish /SourceFile:FastWrappers-TSQL.dacpac /TargetServerName:YourServer /TargetDatabaseName:FastWrappers-TSQL /TargetTrustServerCertificate:True /p:IncludeCompositeObjects=True
```

### Upgrading

- **With the .sql script**: run the new script on the server. The existing database is kept, the assembly, the procedures and the function are recreated, and the hash of the previous assembly is removed from `sys.trusted_assemblies`.
- **With the .bak file**: back up the certificate of the passwords first ([how](#2-back-the-certificate-up)): it is replaced, with the list of the allowed directories. Then restore the new backup with `REPLACE`, then run the `FastWrappers-TSQL.trust.sql` of the new version. It also removes the hashes of the previous versions.
- **With the .dacpac**: run the `FastWrappers-TSQL.trust.sql` of the new version, then deploy. The hash of the version being replaced is kept until the next run of the script.

⚠️ **`TRUSTWORTHY` is turned off** (from 1.3.0) when a previous installation left it `ON`: the `.dacpac` used to set it, and this README used to propose it for development servers. If you added objects of your own to this database that rely on it, check them before upgrading.

**Upgrading from 1.3.x**: no parameter was renamed or removed, and the encrypted values you have still work. The procedures now run as the user `FastWrappers_KeyReader`: this changes nothing for the callers.

⚠️ **Upgrading from 1.2.x**: no parameter was renamed or removed. Three behaviors of the procedures change:
- **Double quotes** in a value reach FastTransfer and FastBCP as they are written (`SELECT * FROM "dbo"."orders"`). Before, they were lost unless doubled: remove the workaround (`""dbo"".""orders""`) from your calls.
- A `@query`, `@dataDrivenQuery` or `@license` of 4000 characters or more is **refused**. SQL Server used to cut it without an error, and the cut query was run. Put a long query in a file and use `@fileInput` (`@inputFile` with FastBCP).
- When the call is **cancelled** (stop in SSMS, client timeout, `KILL`), the FastTransfer or FastBCP process is stopped too. It used to go on in the background.

**Upgrading from 1.1.x**: no parameter was renamed or removed, existing calls keep working. The `.sql` script now also removes the `RunFastTransfer_Secure` / `RunFastBCP_Secure` procedures generated by a `.bak` or dacpac deployment, which used to block the upgrade.

⚠️ **Upgrading from 1.0.x installed with the .sql script**: the FastBCP parameters are now the same as in the `.bak` and in this README. Rename `@fastBcpDir` → `@fastBCPDir`, `@sourceConnectStringEnc` → `@sourceconnectStringSecure`, `@sourcepasswordEnc` → `@sourcepasswordSecure` and `@trusted` → `@isTrusted` in your calls. The FastBCP formatting parameters (`@delimiter`, `@dateformat`, `@encoding`, `@decimalSeparator`, `@boolformat`) now default to `NULL`, so FastBCP's own defaults apply.

### Trusting the assembly

The `.sql` script trusts the assembly itself: nothing to do. With the `.bak` or the `.dacpac`, run `FastWrappers-TSQL.trust.sql`, from the same release, as `sysadmin`. It can be run again. It:
- enables CLR integration
- adds the hash of the assembly of this release to `sys.trusted_assemblies` (`sp_add_trusted_assembly`), and removes the hashes of the previous versions
- sets `TRUSTWORTHY` to `OFF` on the database if it was `ON`

Only this exact assembly is trusted, so the script of each new version must be run.

#### Trusting the publisher instead (optional)

As the assembly is signed, SQL Server can trust the certificate that signs it. Set `@TrustPublisher = 1` at the top of `FastWrappers-TSQL.trust.sql`: the script creates the certificate (public part) and a login made from it in `master`, and grants `UNSAFE ASSEMBLY` to this login, which cannot connect.

| | Hash (default) | Publisher certificate |
|---|---|---|
| What is trusted | This assembly only | Every assembly signed by Architecture & Performance |
| New version | Run the script of the new version | Nothing to do, until the certificate is renewed |

Keep the hash unless you upgrade many servers with the `.bak` or the `.dacpac`.

⚠️ Do not grant `UNSAFE ASSEMBLY` from the **strong name key** of the assembly (`CREATE ASYMMETRIC KEY`): this key is public, in this repository. Anyone could sign an assembly with it.

To check the signature of an installed assembly, save it to a file and read its properties:
```powershell
$c = New-Object System.Data.SqlClient.SqlConnection 'Server=YourServer;Database=FastWrappers-TSQL;Integrated Security=True;TrustServerCertificate=True'
$c.Open(); $q = $c.CreateCommand()
$q.CommandText = "SELECT content FROM sys.assembly_files WHERE name LIKE '%FastWrappers_TSQL%' AND file_id = 1"
[IO.File]::WriteAllBytes("$env:TEMP\FastWrappers_TSQL.dll", $q.ExecuteScalar()); $c.Close()
Get-AuthenticodeSignature "$env:TEMP\FastWrappers_TSQL.dll" | Format-List Status, SignerCertificate
```

### Binaries and permissions

- FastTransfer and FastBCP are **not** included: install them on the SQL Server machine. A license is required, including for the free 30-day trial (exit code 99 without a valid license, 100 when it has expired).
- `@fastTransferDir` / `@fastBCPDir` can be the directory containing the binary (e.g. `D:\FastTransfer` or `D:\FastBCP\`) or the full path of the executable (e.g. `D:\FastBCP\FastBCP.exe`).
- The processes run under the **SQL Server service account** (e.g. `NT Service\MSSQLSERVER`). This account needs read/execute permission on the binaries and the license file, and write permission on the FastBCP output directories. With `@isSourceTrusted`, `@isTargetTrusted` or `@isTrusted`, the connections are made with this account.
- With the FastBCP backup sources (`backup_mssql`, `backup_rman`), this account also needs read permission on the backup files. FastBCP keeps an index of the opened backups in the local application data of the account: if the account has no usable profile, set the `FASTBCP_INDEX_DIR` environment variable (machine level, then restart the SQL Server service).

- With `@settingsFile`, FastTransfer creates a `logs` directory in its working directory, which is the one of SQL Server and is usually not writable (exit code 2). Set `Serilog:Properties:LogDirectory` to a full path the service account can write to.
- The FastTransfer backup sources need the same read permission on the backup files, and keep their index the same way as FastBCP. The environment variable is `FASTTRANSFER_INDEX_DIR`.

⚠️ The members of the executor roles choose the binary directory, and the process runs under the SQL Server service account. Limit them to the directories of `dbo.AllowedDirectories` ([how](#3-list-the-allowed-directories); while it is empty, any directory is accepted), grant these roles to trusted users only, and give the service account no more rights than it needs.

### Passwords encrypted with a key of the server

From 1.4.0, `dbo.EncryptStringWithKey` encrypts a password or a connection string with a **certificate of the `FastWrappers-TSQL` database**. The key never leaves SQL Server, and is not in this repository, unlike the one of `dbo.EncryptString`.

#### 1. Create the certificate

With the `.sql` script, replace `<CHANGE_ME>` in the `SETTINGS`, at the top, before you run it:

```sql
DECLARE @MasterKeyPassword NVARCHAR(128) = N'<CHANGE_ME>';
DECLARE @RebuildCertificate BIT = 0;
```

- Password not changed: no certificate is created, the rest is installed.
- Certificate already there: it is **kept**, whatever the password.
- `@RebuildCertificate = 1`: it is created again. The passwords it encrypted can no longer be read, and must be encrypted again.

After an installation with the `.bak` or the `.dacpac`, or later, use the procedure that the script calls (`db_owner` only):

```sql
EXEC dbo.CreateEncryptionCertificate
     @MasterKeyPassword = N'<a strong password>';
```

Keep this password: it protects the master key of the database, and is needed to move the database to another server.

#### 2. Back the certificate up

Without it, the encrypted values are lost. Keep the two files and their password out of the server:

```sql
BACKUP CERTIFICATE FastWrappersCert
TO FILE = 'D:\Safe\FastWrappersCert.cer'
WITH PRIVATE KEY (
     FILE = 'D:\Safe\FastWrappersCert.pvk',
     ENCRYPTION BY PASSWORD = '<another strong password>');
```

#### 3. List the allowed directories

```sql
INSERT dbo.AllowedDirectories (DirectoryPath)
VALUES (N'D:\FastTransfer'),
       (N'D:\FastBCP');
```

The members of the executor roles choose the directory of the program, which receives the password. So a value encrypted with a key is **refused while this table is empty**. As soon as it has a row, it applies to **all the calls** of the two procedures, subdirectories included. The executor roles can neither read nor change it.

⚠️ The SQL Server service account must not be able to write to these directories: an export could otherwise put a file there.

#### 4. Encrypt, then use the value

```sql
DECLARE @pwd nvarchar(4000) = dbo.EncryptStringWithKey(
     N'YourPassword',
     N'Certificate',
     N'FastWrappersCert');

EXEC dbo.xp_RunFastTransfer_secure
     ...
     @sourceUser = N'etl_reader',
     @sourcePasswordSecure = @pwd,
```

The value starts with `{cert:FastWrappersCert}`: the procedures find the key with it, and need no other parameter. Each call can use several keys, and the values of `dbo.EncryptString` still work.

| Parameter | Default | Values |
|---|---|---|
| `@plainText` | | Up to about 2500 characters (fewer with accents) |
| `@encoderType` | `Certificate` | `Certificate` or `AsymKey` |
| `@keyName` | `FastWrappersCert` | A certificate or an asymmetric key of the database, protected by its master key |

SQL Server does not accept a call with fewer arguments: write `DEFAULT` for the ones you leave out. Symmetric keys are not accepted, because a function cannot open them.

To use a key of your own, let the procedures read it:

```sql
CREATE ASYMMETRIC KEY MyKey WITH ALGORITHM = RSA_2048;
GRANT CONTROL ON ASYMMETRIC KEY::MyKey TO FastWrappers_KeyReader;
```

#### What it protects

- A member of an executor role can **use** an encrypted password, but cannot decrypt it: the two procedures and the function run as the user `FastWrappers_KeyReader`, which has no login, and is the only one with a permission on the key.
- The password is not on the command line of the process: it is in a variable of this process only, with FastTransfer 1.2 or FastBCP 1.8.1, or later. With an older version, it is on the command line, as before. A **connection string** always is: put a [secret reference](#passwords-as-secret-references) in it.
- A member also chooses the server to connect to, so they could send the password to a server of their own. Grant the roles to trusted users only.
- A `db_owner` of this database and a `sysadmin` can decrypt.

#### Move or restore

| Case | What to do |
|---|---|
| Upgrade with the `.sql` or the `.dacpac` | Nothing: the certificate and the directories are kept |
| Upgrade with the `.bak` | Both are **replaced** by an empty database: restore the certificate (below), and fill the directories again |
| Database restored on another server | `OPEN MASTER KEY DECRYPTION BY PASSWORD = '...'; ALTER MASTER KEY ADD ENCRYPTION BY SERVICE MASTER KEY;` |

```sql
CREATE MASTER KEY ENCRYPTION BY PASSWORD = '<a strong password>';
CREATE CERTIFICATE FastWrappersCert
FROM FILE = 'D:\Safe\FastWrappersCert.cer'
WITH PRIVATE KEY (
     FILE = 'D:\Safe\FastWrappersCert.pvk',
     DECRYPTION BY PASSWORD = '<the password of the backup>');
EXEC dbo.CreateEncryptionCertificate;  -- keeps it, and grants the permission
```

### Passwords as secret references

With FastTransfer 1.2 or FastBCP 1.8.1, or later. Instead of an encrypted password, `@sourcePasswordSecure`, `@targetPasswordSecure` and `@sourcepasswordSecure` accept a **secret reference**, in clear: `{secret:<store>:<path>}`. The program reads the secret itself when the run starts, so the password is neither in the T-SQL code nor on the command line of the process.

```sql
     @sourceUser = N'etl_reader',
     @sourcePasswordSecure = N'{secret:file:erp_reader}',
```

- The secret is read by the **SQL Server service account**. The Windows Credential Manager (`wincred`, default store on Windows) holds the credentials of one account only: create the credential as this account, or use another store (`file`, `keepass`, `env`, and `keyring` or `bao` from 1.3).
- For the `file` store, give the directory with `FASTTRANSFER_SECRETS_FILE_DIR` (`FASTBCP_SECRETS_FILE_DIR` for FastBCP) or in the `Secrets` section of `@settingsFile`. An environment variable must be set at machine level, then the SQL Server service restarted.
- In a connection string, write the reference as the value of a key (`Password={secret:...}`), then encrypt the string as usual.

See the documentation of [FastTransfer](https://fasttransfer-docs.arpe.io/latest/documentation/cli/secrets) and [FastBCP](https://fastbcp-docs.arpe.io/latest/documentation/cli/secrets).

## Security Roles

The FastWrappers-TSQL database includes two predefined database roles to manage access to the stored procedures:

### 1. **FastTransfer_Executor**

This role grants `EXECUTE` permission on the **xp_RunFastTransfer_secure** stored procedure.

**Usage:**
```sql
-- Add a user to the FastTransfer_Executor role
ALTER ROLE [FastTransfer_Executor] ADD MEMBER [YourUserName];
GO
```

**Purpose:** Allows users to perform data transfers between databases without granting them broader permissions.

### 2. **FastBCP_Executor**

This role grants `EXECUTE` permission on the **xp_RunFastBCP_secure** stored procedure.

**Usage:**
```sql
-- Add a user to the FastBCP_Executor role
ALTER ROLE [FastBCP_Executor] ADD MEMBER [YourUserName];
GO
```

**Purpose:** Allows users to export data to files without granting them broader permissions.

### Combined Access

To grant a user access to both FastTransfer and FastBCP:

```sql
-- Add user to both roles
ALTER ROLE [FastTransfer_Executor] ADD MEMBER [YourUserName];
ALTER ROLE [FastBCP_Executor] ADD MEMBER [YourUserName];
GO
```

**Note:** Both roles can also run **dbo.EncryptStringWithKey**. For **dbo.EncryptString**, the `.sql` script grants it to both roles; with the `.bak` or the `.dacpac`, grant it explicitly:

```sql
GRANT EXECUTE ON dbo.EncryptString TO [FastTransfer_Executor];
GRANT EXECUTE ON dbo.EncryptString TO [FastBCP_Executor];
GO
```

## Available Stored Procedures

Once installed and configured, the FastWrappers-TSQL assembly provides the following objects:

### 1. **dbo.EncryptStringWithKey** and **dbo.EncryptString** - Password Encryption Functions
```sql
SELECT dbo.EncryptStringWithKey(
     N'YourPassword',
     N'Certificate',
     N'FastWrappersCert');
```
Encrypts a string with a certificate or an asymmetric key of the database: see [Passwords encrypted with a key of the server](#passwords-encrypted-with-a-key-of-the-server). Its values go in the same parameters as those of `dbo.EncryptString`:

```sql
SELECT dbo.EncryptString('YourPassword')
```
Encrypts a string using AES-256. Use this function to generate the values of the `...Secure` parameters: passwords (`@sourcePasswordSecure`, `@targetPasswordSecure`, `@sourcepasswordSecure`) and connection strings (`@sourceConnectStringSecure`, `@targetConnectStringSecure`, `@sourceconnectStringSecure`).

**Returns:** Base64-encoded encrypted string

⚠️ The AES key is hard coded in `KeyProvider.cs` as a sample, and it is public: with the released packages, anyone who reads an encrypted value can decrypt it. For production use, take `dbo.EncryptStringWithKey` or [secret references](#passwords-as-secret-references).

### 2. **dbo.xp_RunFastTransfer_secure** - Data Transfer Wrapper
```sql
EXEC dbo.xp_RunFastTransfer_secure @fastTransferDir = '...', ...
```
Wraps the **FastTransfer** CLI to transfer data between databases with streaming and parallel processing for high performance.

**Key Features:**
- Supports 22 source connection types (clickhouse, duckdb, duckdbstream, hana, mssql, mysql, nzsql, odbc, oledb, oraodp, pgcopy, pgsql, teradata), including the ADBC drivers (adbc_mssql, adbc_pgsql, adbc_oracle, adbc_netezza, adbc_db2, adbc_teradata, adbc_informix) and the backup sources (backup_mssql, backup_rman)
- Supports 18 target connection types (clickhousebulk, duckdb, hanabulk, msbulk, mysqlbulk, nzbulk, orabulk, oradirect, pgcopy, pgsql, teradata), including the ADBC drivers (adbc_mssql, adbc_pgsql, adbc_oracle, adbc_netezza, adbc_db2, adbc_teradata, adbc_informix)
- The `adbc_*` types work as a pair: `adbc_*` on the source and on the target. The `backup_*` sources need an `adbc_*` target
- Load of a table straight from SQL Server backups (`.bak`, and `.trn` log backups up to a point in time) and Oracle RMAN backup sets, without restoring them
- Parallel methods: None, Random, DataDriven, DBPartition, RangeId, Ntile, Timepartition, Physical (PostgreSQL, SQL Server, Oracle, Netezza and backup sources). Ctid, Physloc, Rowid and NZDataSlice are deprecated since FastTransfer 1.0 and replaced by Physical; they still work
- Automatic column mapping by position or name
- Encrypted connection strings and passwords using AES-256
- Configurable batch sizes and parallelism degree
- Load modes: Append, Truncate, Create (creates the target table from the source)
- Work tables support for staging data
- Custom data-driven distribution queries
- File import with `duckdbstream` (CSV, TSV, JSON, Parquet...) and DuckDB as a source or a target, without database nor credentials

**Parameters:**

| Parameter | Default | Description |
|---|---|---|
| `@fastTransferDir` | *required* | Directory of the FastTransfer binary, or full path of the executable |
| `@sourceConnectionType` | *required* | See the connection types above |
| `@sourceConnectStringSecure` | NULL | Encrypted source connection string. Exclusive with server/DSN/credentials/database |
| `@sourceServer` | NULL | `Host`, `Host:Port`, `Host\Instance` or `Host:Port/TNSService`. For DuckDB, the `.duckdb` file or `:memory:`. With `backup_mssql` and `backup_rman`: directory of the backups. Required unless a connection string or a DSN is used |
| `@sourceDSN` | NULL | ODBC DSN (instead of `@sourceServer`). The database and the credentials are optional: the DSN can hold them |
| `@sourceProvider` | NULL | OLEDB provider (e.g. `MSOLEDBSQL`, `NZOLEDB`) |
| `@isSourceTrusted` | 0 | Integrated authentication on the source. Without it, `@sourceUser` and `@sourcePasswordSecure` are required (except with a connection string, a DSN, a DuckDB or a backup source) |
| `@sourceUser` / `@sourcePasswordSecure` | NULL | Source credentials. The password is encrypted, or a [secret reference](#passwords-as-secret-references). With `backup_mssql`: private key file of an encrypted backup and its password. Not used with `backup_rman` |
| `@sourceDatabase` | NULL | Source database. Required unless a connection string, a DSN or a DuckDB source is used. With `backup_mssql` and `backup_rman`: names or patterns of the backup files, separated by `;` (e.g. `erp_full.bak;erp_log_*.trn`) |
| `@fileInput` / `@query` | NULL | File containing the SQL query, or SQL query of less than 4000 characters (mutually exclusive) |
| `@sourceSchema` / `@sourceTable` | NULL | Source table (required by the methods Physical and DBPartition) |
| `@targetConnectionType` | *required* | See the connection types above |
| `@targetConnectStringSecure` | NULL | Encrypted target connection string. Exclusive with server/credentials/database |
| `@targetServer` / `@targetDatabase` | NULL | Target server and database. Required unless a connection string is used. For a DuckDB target, `@targetServer` is the `.duckdb` file and no database nor credentials are needed |
| `@isTargetTrusted` | 0 | Integrated authentication on the target |
| `@targetUser` / `@targetPasswordSecure` | NULL | Target credentials. The password is encrypted, or a [secret reference](#passwords-as-secret-references) |
| `@targetSchema` / `@targetTable` | *required* | Target table |
| `@loadMode` | *required* | `Append`, `Truncate` or `Create`. ⚠️ `Create` creates the target table when it does not exist, and **truncates** it when it exists |
| `@batchSize` | 1048576 | Bulk copy batch size. Not used with an `adbc_*` target |
| `@useWorkTables` | 0 | Load through intermediate work tables (useful with a CCI target). Refused by FastTransfer with an `adbc_*` target |
| `@method` | `None` | Parallel method (see above). `backup_mssql` and `backup_rman` accept `None` and `Physical` only |
| `@distributeKeyColumn` | NULL | Required for Random, DataDriven, RangeId, Ntile and Timepartition. For Timepartition: `(datecolumn,year)`, `(datecolumn,year,month)`, `(datecolumn,year,month,day)` or `(datecolumn,year,week)` |
| `@dataDrivenQuery` | NULL | Query returning the distinct values for DataDriven |
| `@degree` | 4 | Degree of parallelism (0 = all cores, negative = cores / abs(degree)). Required when `@method` is not `None` |
| `@mapmethod` | `Position` | `Position` or `Name` |
| `@runId` | NULL | Run identifier for logging (GUID generated if NULL) |
| `@settingsFile` | NULL | Custom FastTransfer settings file (logging) |
| `@debug` | 0 | Print the command line and the FastTransfer output |
| `@noBanner` | 0 | Disable the FastTransfer banner |
| `@license` | NULL | Path, URL or content of the license file (default: `FastTransfer.lic` in the working directory, then next to the binary) |
| `@loglevel` | `information` | `error`, `warning`, `information`, `debug` or `verbose`. The metrics of the result set are read from the logs: with `error` the transfer runs but they stay at 0 |
| `@inferDataType` | NULL (FastTransfer: `fast`) | With `@loadMode = 'Create'`, column types of the created table: `fast` (types of the source), `best` (scan of the data: Oracle sources and files) or `allvarchar` |

### 3. **dbo.xp_RunFastBCP_secure** - Data Export Wrapper
```sql
EXEC dbo.xp_RunFastBCP_secure @fastBCPDir = '...', ...
```
Wraps the **FastBCP** CLI to export data from databases to files with streaming and parallel processing for high performance.

**Key Features:**
- Supports 21 connection types (clickhouse, hana, msoledbsql, mssql, mysql, nzcopy, nzoledb, nzsql, odbc, oledb, oraodp, pgcopy, pgsql, teradata) including the ADBC drivers (adbc_mssql, adbc_pgsql, adbc_oracle, adbc_netezza, adbc_teradata) and the backup sources (backup_mssql, backup_rman)
- Export from SQL Server backups (`.bak`: full, differential, striped, compressed, encrypted) and Oracle RMAN backup sets, without restoring them and without any database instance
- Multiple output formats: CSV, TSV, JSON, Parquet, BSON, Binary (PostgreSQL COPY), XLSX (Excel), with on-the-fly gzip for csv.gz, tsv.gz and json.gz. The `adbc_*` and `backup_*` connection types write Parquet only
- Parquet compression codecs: Zstd (default), Snappy, Gzip, Lz4, Lz4Raw, None
- Parallel methods: None, Random, DataDriven, DBPartition, RangeId, Ntile, Timepartition, Physical (Ctid, Physloc, Rowid and NZDataSlice are deprecated in FastBCP and replaced by Physical; they still work with a warning)
- Cloud storage support: AWS S3, Azure Blob Storage, Azure Data Lake Gen2, Google Cloud Storage, S3-Compatible, OneLake
- Configurable CSV/TSV formatting (delimiter, quotes, date format, decimal separator, boolean format, encoding)
- Encrypted connection strings and passwords using AES-256
- File merge option for parallel exports
- Timestamped output files
- YAML configuration file support (`@config`)
- OpenTelemetry trace propagation (`@traceparent`)

**Parameters:**

| Parameter | Default | Description |
|---|---|---|
| `@fastBCPDir` | *required* | Directory of the FastBCP binary, or full path of the executable |
| `@connectionType` | *required* | See the connection types above |
| `@sourceconnectStringSecure` | NULL | Encrypted connection string. Exclusive with DSN/provider/server/credentials/trusted/database |
| `@sourcedsn` | NULL | ODBC DSN (exclusive with provider/server) |
| `@sourceprovider` | NULL | OLEDB provider (e.g. `MSOLEDBSQL`, `NZOLEDB`) |
| `@sourceserver` | NULL | `Server`, `Server\Instance` or `Server:Port`. With `backup_mssql` and `backup_rman`: directory of the backups |
| `@sourceuser` / `@sourcepasswordSecure` | NULL | Credentials. The password is encrypted, or a [secret reference](#passwords-as-secret-references). With `backup_mssql`: private key file of an encrypted backup and its password. Not used with `backup_rman` |
| `@isTrusted` | 0 | Integrated authentication (exclusive with user/password). Not used with `backup_mssql` and `backup_rman` |
| `@sourcedatabase` | NULL | Required when no connection string is used. With `backup_mssql` and `backup_rman`: names or patterns of the backup files, separated by `;` (e.g. `sales_*.bak`, `sales_full.bak;sales_diff.bak`) |
| `@applicationintent` | `ReadOnly` | `ReadOnly` or `ReadWrite` (mssql, msoledbsql and oledb only) |
| `@inputFile` / `@query` | NULL | File containing the SQL query, or SQL query (mutually exclusive) |
| `@sourceschema` / `@sourcetable` | NULL | Source table |
| `@outputFile` | NULL | Output file name. The extension sets the format: `.csv`, `.tsv`, `.json`, `.bson`, `.parquet`, `.xlsx`, binary, and `.csv.gz`, `.tsv.gz`, `.json.gz` |
| `@outputDirectory` | NULL | Output directory (local or cloud). Supports `{sourcedatabase}`, `{sourceschema}` and `{sourcetable}` placeholders |
| `@delimiter` | NULL (FastBCP: `\|`) | Field delimiter |
| `@usequotes` | 0 | Quote string fields |
| `@dateformat` | NULL (FastBCP: `yyyy-MM-dd HH:mm:sszzz`) | .NET date format, e.g. `yyyy-MM-dd HH:mm:ss` |
| `@encoding` | NULL (FastBCP: `UTF-8`) | e.g. `UTF-8`, `windows-1252` |
| `@decimalSeparator` | NULL (FastBCP: `,`) | `.` or `,` |
| `@parquetcompression` | `zstd` | None, Snappy, Gzip, Lz4, Lz4Raw, Zstd (case insensitive) |
| `@degree` | -2 | 0 = all cores, negative = cores / abs(degree), or a fixed degree |
| `@method` | `None` | Parallel method (case insensitive, see above). `backup_mssql` and `backup_rman` accept `None` and `Physical` only |
| `@distributeKeyColumn` | NULL | Distribution column. For Timepartition: `(datecolumn,year)`, `(datecolumn,year,month)` or `(datecolumn,year,month,day)` |
| `@datadrivenquery` | NULL | Query returning the distinct values for DataDriven |
| `@mergeDistributedFile` | 0 | Merge the files produced by a parallel export into one file |
| `@timestamped` | 0 | Add a `_yyyyMMddHHmm` timestamp to the file name |
| `@noheader` | 0 | No header line (CSV only) |
| `@boolformat` | NULL (FastBCP: `automatic`) | Boolean output format |
| `@runid` | NULL | Run identifier for logging |
| `@traceparent` | NULL | W3C traceparent for OpenTelemetry, e.g. `00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01` |
| `@settingsfile` | NULL | Custom FastBCP settings file (logging) |
| `@config` | NULL | YAML config file. Parameters passed to the procedure override the config values |
| `@cloudprofile` | NULL | Cloud provider profile when `@outputDirectory` is on object storage |
| `@license` | NULL | Path, URL or content of the license file (default: `FastBCP.lic` in the working directory, then next to the binary). `adbc_*` and `backup_*` need the ADBC driver block in the license |
| `@loglevel` | `Information` | `Information` or `Debug` |
| `@nobanner` | 0 | Disable the FastBCP banner |
| `@debug` | 0 | Print the command line and the FastBCP output |

**Note:** `@method`, `@degree`, `@mergeDistributedFile`, `@parquetcompression`, `@applicationintent` and `@loglevel` have a default value and are always passed to FastBCP, so they override the same values in a `@config` file. Pass them explicitly to the value you want.

## Logging and Output

### FastTransfer Output

**xp_RunFastTransfer_secure** returns a result set with the transfer metrics:

| Column | Type | Description |
|--------|------|-------------|
| targetdatabase | nvarchar(128) | Target database name |
| targetSchema | nvarchar(128) | Target schema name |
| targetTable | nvarchar(128) | Target table name |
| TotalRows | bigint | Number of rows transferred |
| TotalColumns | int | Number of columns transferred |
| TotalCells | bigint | Total cells transferred (rows × columns) |
| TotalTimeMs | bigint | Total execution time in milliseconds |
| Status | int | Exit code (0 = success, non-zero = error) |
| StdErr | nvarchar(max) | Error message and end of the FastTransfer output if Status ≠ 0 |

**Example output:**
```
targetdatabase  targetSchema  targetTable  TotalRows  TotalColumns  TotalCells   TotalTimeMs  Status  StdErr
postgres        public        orders       15000000   9             135000000    27502        0       
```

### FastBCP Output

**xp_RunFastBCP_secure** returns a result set with the export metrics:

| Column | Type | Description |
|--------|------|-------------|
| sourcedatabase | nvarchar(1000) | Source database name |
| source | nvarchar(max) | Query, input file or `database.schema.table` |
| TotalRows | bigint | Number of rows exported |
| TotalColumns | int | Number of columns exported |
| TotalCells | bigint | Total cells exported (rows × columns) |
| TotalTimeMs | bigint | Total execution time in milliseconds |
| Status | int | Exit code (0 = success, non-zero = error) |
| Directory | nvarchar(max) | Output directory |
| Files | nvarchar(max) | Files created (comma separated). The merged file when `@mergeDistributedFile = 1`. Empty for a `backup_*` source with `@method = 'Physical'` and no merge: FastBCP does not log the names of these files (`<name>_chunk_NNN.parquet` in the output directory) |
| StdOut | nvarchar(max) | End of the FastBCP output (only with `@debug = 1`) |
| StdErr | nvarchar(max) | Error message and end of the FastBCP output if Status ≠ 0 |

When the procedure fails (Status ≠ 0), the result set is returned and then an error is raised, so that a calling job or `TRY...CATCH` sees the failure.

### Debug Mode (@debug = 1)

When you set `@debug = 1`, both stored procedures also output in the Messages tab:

1. **The complete command line** being executed:
   ```
   FastTransfer Command D:\FastTransfer\FastTransfer.exe --sourceconnectiontype "mssql" --sourceserver "localhost" --sourceuser "FastUser" --sourcepassword "<hidden>" ...
   ```
   *(Passwords and connection strings are masked with `<hidden>`)*

2. **The full console output (stdout)** of FastTransfer or FastBCP: progress, detailed logs, metrics, warnings.

## Usage Examples

All the examples use encrypted passwords: replace them with the values of `dbo.EncryptStringWithKey` ([how](#passwords-encrypted-with-a-key-of-the-server)) or of `dbo.EncryptString`.

### Copy one table using 12 threads between two MSSQL instances 
```TSQL
EXEC dbo.xp_RunFastTransfer_secure
     @fastTransferDir = 'C:\FastTransfer\win-x64\latest\',
     @sourceConnectionType = N'mssql',
     @sourceServer = N'localhost',
     @sourceUser = N'FastUser',
     @sourcePasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
     @sourceDatabase = N'tpch_test',
     @sourceSchema = N'dbo',
     @sourceTable = N'orders',
     @targetConnectionType = N'msbulk',
     @targetServer = N'localhost\SS2025',
     @targetUser = N'FastUser',
     @targetPasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
     @targetDatabase = N'tpch_test',
     @targetSchema = N'dbo',
     @targetTable = N'orders_3',
     @loadMode = N'Truncate',
     @batchSize = 130000,
     @method = N'RangeId',
     @distributeKeyColumn = N'o_orderkey',
     @degree = 12,
     @mapmethod = 'Name',
     @runId = N'CLRWrap_Run_MS2MS_20250328'
```

### Copy one table from Oracle to SQL Server using 12 threads 
```TSQL
EXEC dbo.xp_RunFastTransfer_secure
     @fastTransferDir = 'C:\FastTransfer\win-x64\latest\',
     @sourceConnectionType = N'oraodp',
     @sourceServer = N'oraserver:1521/ORCLPDB1',
     @sourceUser = N'TPCH',
     @sourcePasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
     @sourceDatabase = N'ORCLPDB1',
     @sourceSchema = N'TPCH',
     @sourceTable = N'ORDERS',
     @targetConnectionType = N'msbulk',
     @targetServer = N'localhost',
     @isTargetTrusted = 1,
     @targetDatabase = N'tpch_test',
     @targetSchema = N'dbo',
     @targetTable = N'orders',
     @loadMode = N'Truncate',
     @method = N'Physical',
     @degree = 12,
     @mapmethod = 'Name',
     @runId = N'CLRWrap_Run_ORA2MS_20250328'
```

### Copy one table by month using 8 threads (Timepartition) 
```TSQL
EXEC dbo.xp_RunFastTransfer_secure
     @fastTransferDir = 'D:\FastTransfer',
     @sourceConnectionType = N'mssql',
     @sourceServer = N'localhost',
     @isSourceTrusted = 1,
     @sourceDatabase = N'AdventureWorks2022',
     @sourceSchema = N'Sales',
     @sourceTable = N'SalesOrderHeader',
     @targetConnectionType = N'msbulk',
     @targetServer = N'localhost',
     @isTargetTrusted = 1,
     @targetDatabase = N'staging',
     @targetSchema = N'dbo',
     @targetTable = N'SalesOrderHeader',
     @loadMode = N'Truncate',
     @method = N'Timepartition',
     @distributeKeyColumn = N'(OrderDate,year,month)',
     @degree = 8
```

### Copy a query result using an encrypted connection string 
```TSQL
DECLARE @cs nvarchar(4000) = dbo.EncryptString('Server=localhost;Database=tpch_test;Integrated Security=True;TrustServerCertificate=True');

EXEC dbo.xp_RunFastTransfer_secure
     @fastTransferDir = 'D:\FastTransfer',
     @sourceConnectionType = N'mssql',
     @sourceConnectStringSecure = @cs,
     @query = N'SELECT * FROM dbo.orders WHERE o_orderdate >= ''19980101''',
     @targetConnectionType = N'pgcopy',
     @targetServer = N'pgserver:5432',
     @targetUser = N'postgres',
     @targetPasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
     @targetDatabase = N'tpch',
     @targetSchema = N'public',
     @targetTable = N'orders',
     @loadMode = N'Append'
```

### Import a csv file with DuckDB streaming
```TSQL
EXEC dbo.xp_RunFastTransfer_secure
     @fastTransferDir = 'D:\FastTransfer\latest',
     @sourceConnectionType = N'duckdbstream',
     @sourceServer = N':memory:',
     @query = N'SELECT * FROM read_csv(''D:\temp\orders.csv'')',
     @targetConnectionType = N'msbulk',
     @targetServer = N'localhost',
     @isTargetTrusted = 1,
     @targetDatabase = N'staging',
     @targetSchema = N'dbo',
     @targetTable = N'orders',
     @loadMode = N'Truncate'
```

### Copy one table to PostgreSQL with the ADBC drivers, and create the target table
```TSQL
EXEC dbo.xp_RunFastTransfer_secure
     @fastTransferDir = 'D:\FastTransfer\latest',
     @sourceConnectionType = N'adbc_mssql',
     @sourceServer = N'localhost',
     @isSourceTrusted = 1,
     @sourceDatabase = N'tpch_test',
     @sourceSchema = N'dbo',
     @sourceTable = N'orders',
     @targetConnectionType = N'adbc_pgsql',
     @targetServer = N'pgserver:5432',
     @targetUser = N'loader',
     @targetPasswordSecure = N'{secret:file:pg_loader}',
     @targetDatabase = N'dwh',
     @targetSchema = N'public',
     @targetTable = N'orders',
     @loadMode = N'Create',
     @method = N'RangeId',
     @distributeKeyColumn = N'o_orderkey',
     @degree = 8
```
*(The ADBC drivers need their own block in the license file)*

### Load a table straight from SQL Server backups, as it was at a point in time
```TSQL
EXEC dbo.xp_RunFastTransfer_secure
     @fastTransferDir = 'D:\FastTransfer\latest',
     @sourceConnectionType = N'backup_mssql',
     @sourceServer = N'D:\Backups\MSSQL',
     @sourceDatabase = N'erp_full.bak;erp_log_*.trn',
     @query = N'SELECT * FROM dbo.orders ASOF(ts:2026-12-07T10:15:00)',
     @targetConnectionType = N'adbc_mssql',
     @targetServer = N'localhost',
     @isTargetTrusted = 1,
     @targetDatabase = N'staging',
     @targetSchema = N'dbo',
     @targetTable = N'orders_20261207',
     @loadMode = N'Create',
     @method = N'Physical',
     @degree = 8
```

### Export one table to a csv file mono thread
```TSQL
EXEC dbo.xp_RunFastBCP_secure
   @fastBCPDir = 'D:\FastBCP\latest',
   @connectionType = 'mssql',
   @sourceserver = 'localhost',
   @sourceuser = 'FastUser',
   @sourcepasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
   @sourcedatabase = 'tpch',
   @sourceschema = 'dbo',
   @sourcetable = 'orders',
   @outputFile = 'orders_output.csv',
   @outputDirectory = 'D:\temp\fastbcpoutput\{sourcedatabase}\{sourceschema}\{sourcetable}',
   @delimiter = '|',
   @usequotes = 1,
   @dateformat = 'yyyy-MM-dd HH:mm:ss',
   @encoding = 'utf-8',
   @method = 'None',
   @runid = 'test_FastBCP_export_orders'
```

### Export one table to 8 parquet files using 8 threads 
```TSQL
EXEC dbo.xp_RunFastBCP_secure
   @fastBCPDir = 'D:\FastBCP\latest',
   @connectionType = 'mssql',
   @sourceserver = 'localhost',
   @sourceuser = 'FastUser',
   @sourcepasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
   @sourcedatabase = 'tpch10_collation_bin2',
   @sourceschema = 'dbo',
   @sourcetable = 'orders_15M',
   @outputFile = 'orders_output.parquet',
   @outputDirectory = 'D:\temp\fastbcpoutput\{sourcedatabase}\{sourceschema}\{sourcetable}',
   @parquetcompression = 'Zstd',
   @method = 'Physical',
   @degree = 8,
   @mergeDistributedFile = 0
```

### Export one table to one csv file per month using 8 threads 
```TSQL
EXEC dbo.xp_RunFastBCP_secure
   @fastBCPDir = 'D:\FastBCP\latest',
   @connectionType = 'mssql',
   @sourceserver = 'localhost',
   @sourceuser = 'FastUser',
   @sourcepasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
   @sourcedatabase = 'tpch10_collation_bin2',
   @query = 'SELECT * FROM (SELECT *, year(o_orderdate)*100+month(o_orderdate) o_ordermonth FROM orders_15M) src',
   @outputFile = 'orders_output.csv',
   @outputDirectory = 'D:\temp\fastbcpoutput\{sourcedatabase}\orders_15M',
   @method = 'DataDriven',
   @distributeKeyColumn = 'o_ordermonth',
   @degree = 8,
   @mergeDistributedFile = 0
```

The same export with the Timepartition method (one sub-directory per year, e.g. `year=2024`), without building the month column in a query:
```TSQL
EXEC dbo.xp_RunFastBCP_secure
   @fastBCPDir = 'D:\FastBCP\latest',
   @connectionType = 'mssql',
   @sourceserver = 'localhost',
   @isTrusted = 1,
   @sourcedatabase = 'tpch10_collation_bin2',
   @sourceschema = 'dbo',
   @sourcetable = 'orders_15M',
   @outputFile = 'orders_output.csv',
   @outputDirectory = 'D:\temp\fastbcpoutput\{sourcedatabase}\{sourceschema}\{sourcetable}',
   @method = 'Timepartition',
   @distributeKeyColumn = '(o_orderdate,year)',
   @degree = 8
```

### Export a table to a parquet file with the ADBC driver and trace propagation 
```TSQL
EXEC dbo.xp_RunFastBCP_secure
   @fastBCPDir = 'D:\FastBCP\latest',
   @connectionType = 'adbc_mssql',
   @sourceserver = 'localhost:1433',
   @sourceuser = 'FastUser',
   @sourcepasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
   @sourcedatabase = 'tpch',
   @sourceschema = 'dbo',
   @sourcetable = 'orders',
   @outputFile = 'orders.parquet',
   @outputDirectory = 'D:\temp\fastbcpoutput\orders',
   @traceparent = '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01',
   @runid = 'orders_parquet_export'
```
*(The ADBC drivers write Parquet only. `adbc_teradata` refuses integrated authentication)*

### Export a table straight from a SQL Server backup, without restoring it
```TSQL
EXEC dbo.xp_RunFastBCP_secure
   @fastBCPDir = 'D:\FastBCP\latest',
   @connectionType = 'backup_mssql',
   @sourceserver = 'D:\Backups\MSSQL',
   @sourcedatabase = 'sales_full.bak;sales_diff.bak',
   @sourceschema = 'dbo',
   @sourcetable = 'orders',
   @outputFile = 'orders.parquet',
   @outputDirectory = 'D:\temp\fastbcpoutput\orders',
   @method = 'Physical',
   @degree = 8
```

For an encrypted backup (`WITH ENCRYPTION` or TDE), add the private key of the certificate:
```TSQL
   @sourceuser = 'D:\keys\MyCert.pvk',
   @sourcepasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
```

### Export a table straight from an Oracle RMAN backup set
```TSQL
EXEC dbo.xp_RunFastBCP_secure
   @fastBCPDir = 'D:\FastBCP\latest',
   @connectionType = 'backup_rman',
   @sourceserver = 'D:\Backups\RMAN',
   @sourcedatabase = 'full_*',
   @sourceschema = 'SALES',
   @sourcetable = 'ORDERS',
   @outputFile = 'orders.parquet',
   @outputDirectory = 'D:\temp\fastbcpoutput\orders',
   @method = 'Physical',
   @degree = 8
```

More examples in [samples/samples.sql](samples/samples.sql).
