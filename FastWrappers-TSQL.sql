-- =====================================================================
-- FastWrappers-TSQL 1.4.0 - Complete Installation Script
-- (validated with FastTransfer 1.3.0 and FastBCP 1.9.0)
-- =====================================================================
-- This script creates the FastWrappers-TSQL database with all
-- required CLR assemblies, stored procedures, functions, and security roles.
-- =====================================================================
-- Prerequisites:
-- 1. SQL Server 2017 or later (sp_add_trusted_assembly)
-- 2. CLR integration enabled (see instructions below)
-- 3. FastTransfer and FastBCP binaries available
-- =====================================================================

-- =====================================================================
-- SETTINGS: certificate that encrypts the passwords (dbo.EncryptStringWithKey)
-- =====================================================================
-- Replace <CHANGE_ME> with a strong password of your own, and keep it in a safe place: it protects the
-- master key of the FastWrappers-TSQL database, and is needed to move the database to another server.
-- Left as it is, no certificate is created: run the script again, or dbo.CreateEncryptionCertificate, later.
-- An existing certificate is always kept, unless @RebuildCertificate = 1: the passwords it encrypted can
-- then no longer be read, and must be encrypted again.
DROP TABLE IF EXISTS #FastWrappersSettings;
GO
DECLARE @MasterKeyPassword NVARCHAR(128) = N'<CHANGE_ME>';
DECLARE @RebuildCertificate BIT = 0;

SELECT @MasterKeyPassword AS MasterKeyPassword, @RebuildCertificate AS RebuildCertificate INTO #FastWrappersSettings;
GO

-- =====================================================================
-- STEP 1: Enable CLR Integration (if not already enabled)
-- =====================================================================
EXEC sp_configure 'show advanced options', 1;
RECONFIGURE;
GO

EXEC sp_configure 'clr enabled', 1;
RECONFIGURE;
GO

-- =====================================================================
-- STEP 2: Create Database
-- =====================================================================
USE [master]
GO

DECLARE @AllowDatabaseDrop BIT = 0; -- Set to 1 to allow dropping existing FastWrappers-TSQL database

IF EXISTS (SELECT name FROM sys.databases WHERE name = 'FastWrappers-TSQL')
BEGIN
    IF @AllowDatabaseDrop = 1
    BEGIN
        PRINT 'Database FastWrappers-TSQL already exists. Dropping it because @AllowDatabaseDrop = 1...';
        ALTER DATABASE [FastWrappers-TSQL] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
        DROP DATABASE [FastWrappers-TSQL];
        PRINT 'Database FastWrappers-TSQL dropped successfully.';
    END
    ELSE
    BEGIN
        PRINT 'Database FastWrappers-TSQL already exists. Skipping creation because @AllowDatabaseDrop = 0.';
        PRINT 'Existing database will be used. Objects will be recreated/updated.';
    END
END
GO

IF NOT EXISTS (SELECT name FROM sys.databases WHERE name = 'FastWrappers-TSQL')
BEGIN
    CREATE DATABASE [FastWrappers-TSQL]
    
    ALTER DATABASE [FastWrappers-TSQL] SET RECOVERY SIMPLE;
    ALTER DATABASE [FastWrappers-TSQL] SET PAGE_VERIFY CHECKSUM;
    
    PRINT 'Database FastWrappers-TSQL created successfully.';
END
GO

-- =====================================================================
-- STEP 3: Configure Database for CLR with sp_add_trusted_assembly
-- =====================================================================
-- This method uses sp_add_trusted_assembly and is more secure
-- The assembly hex will be injected during the build process

USE [FastWrappers-TSQL];
GO

-- Drop existing assembly if it exists
IF EXISTS (SELECT * FROM sys.assemblies WHERE name = 'FastWrappers_TSQL')
BEGIN
    -- Drop every object bound to the assembly first
    -- (including the ones that the .bak and the .dacpac, provided up to 1.4.0, created under other names)
    DECLARE @dropSql NVARCHAR(MAX) = N'';
    SELECT @dropSql += N'DROP ' + CASE WHEN o.type = 'PC' THEN N'PROCEDURE ' ELSE N'FUNCTION ' END
        + QUOTENAME(SCHEMA_NAME(o.schema_id)) + N'.' + QUOTENAME(o.name) + N';' + CHAR(10)
    FROM sys.assembly_modules am
    JOIN sys.assemblies a ON a.assembly_id = am.assembly_id
    JOIN sys.objects o ON o.object_id = am.object_id
    WHERE a.name = 'FastWrappers_TSQL';
    EXEC sys.sp_executesql @dropSql;

    -- Remove the previous version's hash from the trusted list (avoid accumulating stale hashes)
    DECLARE @oldHash VARBINARY(64);
    SELECT @oldHash = HASHBYTES('SHA2_512', af.content)
    FROM sys.assembly_files af
    JOIN sys.assemblies a ON a.assembly_id = af.assembly_id
    WHERE a.name = 'FastWrappers_TSQL' AND af.file_id = 1;

    IF @oldHash IS NOT NULL AND EXISTS (SELECT * FROM sys.trusted_assemblies WHERE [hash] = @oldHash)
    BEGIN
        EXEC sys.sp_drop_trusted_assembly @hash = @oldHash;
        PRINT 'Previous trusted assembly hash removed.';
    END

    -- Now drop the assembly
    DROP ASSEMBLY [FastWrappers_TSQL];
    PRINT 'Existing assembly [FastWrappers_TSQL] dropped.';
END
GO

-- Add assembly to trusted list BEFORE creating it
DECLARE @assemblyBinary VARBINARY(MAX) = __ASSEMBLY_FROM_0X__;
DECLARE @hash VARBINARY(64) = HASHBYTES('SHA2_512', @assemblyBinary);

-- Remove from trusted list if already exists
IF EXISTS (SELECT * FROM sys.trusted_assemblies WHERE [hash] = @hash)
BEGIN
    EXEC sys.sp_drop_trusted_assembly @hash = @hash;
    PRINT 'Existing trusted assembly hash removed.';
END

-- Add to trusted list
EXEC sys.sp_add_trusted_assembly 
    @hash = @hash,
    @description = N'FastWrappers_TSQL Assembly v1.4.0';
GO

-- Now load the assembly (it's already trusted)
CREATE ASSEMBLY [FastWrappers_TSQL]
FROM __ASSEMBLY_FROM_0X__
WITH PERMISSION_SET = UNSAFE;
GO

PRINT 'Assembly loaded and added to trusted list.';
GO

-- TRUSTWORTHY is not needed: turn it off when a previous installation left it on
IF EXISTS (SELECT * FROM sys.databases WHERE database_id = DB_ID() AND is_trustworthy_on = 1)
BEGIN
    ALTER DATABASE CURRENT SET TRUSTWORTHY OFF;
    PRINT 'TRUSTWORTHY set to OFF.';
END
GO

-- =====================================================================
-- STEP 4: Create CLR Function - EncryptString
-- =====================================================================
USE [FastWrappers-TSQL];
GO

IF EXISTS (SELECT * FROM sys.objects WHERE name = 'EncryptString' AND type IN ('FN', 'TF', 'IF', 'FS'))
BEGIN
    DROP FUNCTION [dbo].[EncryptString];
END
GO

CREATE FUNCTION [dbo].[EncryptString](@plainText [nvarchar](4000))
RETURNS [nvarchar](4000)
WITH EXECUTE AS CALLER
AS EXTERNAL NAME [FastWrappers_TSQL].[FastWrapper.FastTransferCLR].[EncryptString];
GO

PRINT 'Function dbo.EncryptString created successfully.';
GO

-- The user that runs the procedures, the only one that can use the keys (it has no login)
IF USER_ID('FastWrappers_KeyReader') IS NULL
    CREATE USER [FastWrappers_KeyReader] WITHOUT LOGIN;
GO
GRANT CONNECT TO [FastWrappers_KeyReader];
GO

IF EXISTS (SELECT * FROM sys.objects WHERE name = 'EncryptStringWithKey' AND type IN ('FN', 'TF', 'IF', 'FS'))
BEGIN
    DROP FUNCTION [dbo].[EncryptStringWithKey];
END
GO

CREATE FUNCTION [dbo].[EncryptStringWithKey](
	@plainText [nvarchar](4000),
	@encoderType [nvarchar](20) = N'Certificate',
	@keyName [nvarchar](128) = N'FastWrappersCert')
RETURNS [nvarchar](4000)
WITH EXECUTE AS N'FastWrappers_KeyReader'
AS EXTERNAL NAME [FastWrappers_TSQL].[FastWrapper.FastTransferCLR].[EncryptWithKey];
GO

PRINT 'Function dbo.EncryptStringWithKey created successfully.';
GO

-- Directories FastTransfer and FastBCP may be started from (an existing list is kept)
IF OBJECT_ID('dbo.AllowedDirectories', 'U') IS NULL
BEGIN
    CREATE TABLE [dbo].[AllowedDirectories]
    (
    	[DirectoryPath] [nvarchar](400) NOT NULL,
    	CONSTRAINT [PK_AllowedDirectories] PRIMARY KEY ([DirectoryPath]),
    	CONSTRAINT [CK_AllowedDirectories_FullPath] CHECK ([DirectoryPath] LIKE N'[A-Za-z]:\%' OR [DirectoryPath] LIKE N'\\_%')
    );
    PRINT 'Table dbo.AllowedDirectories created successfully.';
END
GO
GRANT SELECT ON [dbo].[AllowedDirectories] TO [FastWrappers_KeyReader];
GO

-- =====================================================================
-- STEP 5: Create CLR Stored Procedure - xp_RunFastTransfer_secure
-- =====================================================================

IF EXISTS (SELECT * FROM sys.objects WHERE name = 'xp_RunFastTransfer_secure' AND type = 'PC')
BEGIN
    DROP PROCEDURE [dbo].[xp_RunFastTransfer_secure];
END
GO

CREATE PROCEDURE [dbo].[xp_RunFastTransfer_secure]
	@fastTransferDir [nvarchar](max),
	@sourceConnectionType [nvarchar](30),
	@sourceConnectStringSecure [nvarchar](4000) = NULL,
	@sourceServer [nvarchar](255) = NULL,
	@sourceDSN [nvarchar](255) = NULL,
	@sourceProvider [nvarchar](1000) = NULL,
	@isSourceTrusted [bit] = 0,
	@sourceUser [nvarchar](1000) = NULL,
	@sourcePasswordSecure [nvarchar](4000) = NULL,
	@sourceDatabase [nvarchar](1000) = NULL,
	@fileInput [nvarchar](4000) = NULL,
	@query [nvarchar](4000) = NULL,
	@sourceSchema [nvarchar](255) = NULL,
	@sourceTable [nvarchar](255) = NULL,
	@targetConnectionType [nvarchar](30),
	@targetConnectStringSecure [nvarchar](4000) = NULL,
	@targetServer [nvarchar](255) = NULL,
	@isTargetTrusted [bit] = 0,
	@targetUser [nvarchar](1000) = NULL,
	@targetPasswordSecure [nvarchar](4000) = NULL,
	@targetDatabase [nvarchar](255) = NULL,
	@targetSchema [nvarchar](255),
	@targetTable [nvarchar](255),
	@loadMode [nvarchar](50),
	@batchSize [int] = 1048576,
	@useWorkTables [bit] = 0,
	@method [nvarchar](50) = N'None',
	@distributeKeyColumn [nvarchar](1000) = NULL,
	@dataDrivenQuery [nvarchar](4000) = NULL,
	@degree [int] = 4,
	@mapmethod [nvarchar](50) = N'Position',
	@runId [nvarchar](255) = NULL,
	@settingsFile [nvarchar](4000) = NULL,
	@debug [bit] = 0,
	@noBanner [bit] = 0,
	@license [nvarchar](4000) = NULL,
	@loglevel [nvarchar](50) = N'information',
	@inferDataType [nvarchar](20) = NULL
WITH EXECUTE AS N'FastWrappers_KeyReader'
AS EXTERNAL NAME [FastWrappers_TSQL].[FastWrapper.FastTransferCLR].[RunFastTransfer_Secure];
GO

PRINT 'Stored procedure dbo.xp_RunFastTransfer_secure created successfully.';
GO

-- =====================================================================
-- STEP 6: Create CLR Stored Procedure - xp_RunFastBCP_secure
-- =====================================================================

IF EXISTS (SELECT * FROM sys.objects WHERE name = 'xp_RunFastBCP_secure' AND type = 'PC')
BEGIN
    DROP PROCEDURE [dbo].[xp_RunFastBCP_secure];
END
GO

CREATE PROCEDURE [dbo].[xp_RunFastBCP_secure]
	@fastBCPDir [nvarchar](1000),
	@connectionType [nvarchar](30),
	@sourceconnectStringSecure [nvarchar](4000) = NULL,
	@sourcedsn [nvarchar](255) = NULL,
	@sourceprovider [nvarchar](1000) = NULL,
	@sourceserver [nvarchar](255) = NULL,
	@sourceuser [nvarchar](1000) = NULL,
	@sourcepasswordSecure [nvarchar](4000) = NULL,
	@isTrusted [bit] = 0,
	@sourcedatabase [nvarchar](1000) = NULL,
	@applicationintent [nvarchar](20) = N'ReadOnly',
	@inputFile [nvarchar](1000) = NULL,
	@query [nvarchar](4000) = NULL,
	@sourceschema [nvarchar](255) = NULL,
	@sourcetable [nvarchar](255) = NULL,
	@outputFile [nvarchar](1000) = NULL,
	@outputDirectory [nvarchar](2000) = NULL,
	@delimiter [nvarchar](10) = NULL,
	@usequotes [bit] = 0,
	@dateformat [nvarchar](25) = NULL,
	@encoding [nvarchar](50) = NULL,
	@decimalSeparator [nvarchar](1) = NULL,
	@parquetcompression [nvarchar](20) = N'zstd',
	@degree [int] = -2,
	@method [nvarchar](50) = N'None',
	@distributeKeyColumn [nvarchar](1000) = NULL,
	@datadrivenquery [nvarchar](4000) = NULL,
	@mergeDistributedFile [bit] = 0,
	@timestamped [bit] = 0,
	@noheader [bit] = 0,
	@boolformat [nvarchar](10) = NULL,
	@runid [nvarchar](255) = NULL,
	@traceparent [nvarchar](55) = NULL,
	@settingsfile [nvarchar](4000) = NULL,
	@config [nvarchar](4000) = NULL,
	@cloudprofile [nvarchar](2000) = NULL,
	@license [nvarchar](4000) = NULL,
	@loglevel [nvarchar](50) = N'Information',
	@nobanner [bit] = 0,
	@debug [bit] = 0
WITH EXECUTE AS N'FastWrappers_KeyReader'
AS EXTERNAL NAME [FastWrappers_TSQL].[FastWrapper.FastBCPCLR].[RunFastBCP_Secure];
GO

PRINT 'Stored procedure dbo.xp_RunFastBCP_secure created successfully.';
GO

-- =====================================================================
-- STEP 7: Create Security Roles
-- =====================================================================

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'FastTransfer_Executor' AND type = 'R')
BEGIN
    CREATE ROLE [FastTransfer_Executor];
    PRINT 'Role [FastTransfer_Executor] created successfully.';
END
ELSE
BEGIN
    PRINT 'Role [FastTransfer_Executor] already exists.';
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'FastBCP_Executor' AND type = 'R')
BEGIN
    CREATE ROLE [FastBCP_Executor];
    PRINT 'Role [FastBCP_Executor] created successfully.';
END
ELSE
BEGIN
    PRINT 'Role [FastBCP_Executor] already exists.';
END
GO

-- Grant EXECUTE permissions
GRANT EXECUTE ON dbo.xp_RunFastTransfer_secure TO [FastTransfer_Executor];
GRANT EXECUTE ON dbo.xp_RunFastBCP_secure TO [FastBCP_Executor];
GRANT EXECUTE ON dbo.EncryptString TO [FastTransfer_Executor];
GRANT EXECUTE ON dbo.EncryptString TO [FastBCP_Executor];
GRANT EXECUTE ON dbo.EncryptStringWithKey TO [FastTransfer_Executor];
GRANT EXECUTE ON dbo.EncryptStringWithKey TO [FastBCP_Executor];
GO

PRINT 'Permissions granted to [FastTransfer_Executor] and [FastBCP_Executor] roles.';
GO

-- =====================================================================
-- STEP 8: Create the certificate that encrypts the passwords (see SETTINGS)
-- =====================================================================

CREATE OR ALTER PROCEDURE [dbo].[CreateEncryptionCertificate]
	@MasterKeyPassword [nvarchar](128) = NULL,
	@CertificateName [sysname] = N'FastWrappersCert',
	@Rebuild [bit] = 0
AS
-- Creates the certificate of dbo.EncryptStringWithKey, protected by the master key of this database.
-- An existing certificate is kept, unless @Rebuild = 1: the values it encrypted can then no longer be read.
-- @MasterKeyPassword is needed only when the database has no master key.
BEGIN
	SET NOCOUNT ON;
	SET XACT_ABORT ON;
	DECLARE @sql [nvarchar](max);
	DECLARE @exists [bit] = CASE WHEN CERT_ID(QUOTENAME(@CertificateName)) IS NULL THEN 0 ELSE 1 END;
	DECLARE @hasMasterKey [bit] = CASE WHEN EXISTS (SELECT * FROM sys.symmetric_keys WHERE [name] = N'##MS_DatabaseMasterKey##') THEN 1 ELSE 0 END;

	IF CHARINDEX(N'}', @CertificateName) > 0
		THROW 50000, 'The name of the certificate cannot contain the character }.', 1;

	IF @exists = 0 AND @hasMasterKey = 0 AND NULLIF(@MasterKeyPassword, N'') IS NULL
		THROW 50000, 'The database has no master key: give its password in @MasterKeyPassword.', 1;

	BEGIN TRANSACTION;

	IF @exists = 1 AND @Rebuild = 1
	BEGIN
		SET @sql = N'DROP CERTIFICATE ' + QUOTENAME(@CertificateName) + N';';
		EXEC (@sql);
	END

	IF @exists = 0 OR @Rebuild = 1
	BEGIN
		IF @hasMasterKey = 0
		BEGIN
			SET @sql = N'CREATE MASTER KEY ENCRYPTION BY PASSWORD = N''' + REPLACE(@MasterKeyPassword, N'''', N'''''') + N''';';
			EXEC (@sql);
		END
		SET @sql = N'CREATE CERTIFICATE ' + QUOTENAME(@CertificateName) + N' WITH SUBJECT = N''FastWrappers-TSQL passwords'', EXPIRY_DATE = N''20991231'';';
		EXEC (@sql);
	END

	SET @sql = N'GRANT CONTROL ON CERTIFICATE::' + QUOTENAME(@CertificateName) + N' TO [FastWrappers_KeyReader];';
	EXEC (@sql);

	COMMIT TRANSACTION;

	IF @exists = 1 AND @Rebuild = 0
		PRINT 'Certificate [' + @CertificateName + '] already exists: kept.';
	ELSE
	BEGIN
		IF @exists = 1
			PRINT 'Certificate [' + @CertificateName + '] created again: encrypt the passwords again, the previous values can no longer be read.';
		ELSE
			PRINT 'Certificate [' + @CertificateName + '] created.';
		IF @hasMasterKey = 1
			PRINT 'The existing master key of the database is used: its password is not changed.';
		PRINT 'Back it up now, with BACKUP CERTIFICATE ... WITH PRIVATE KEY: without it, the encrypted values cannot be read.';
	END
END
GO

-- (the placeholder is cut in two so that a "replace all" does not change it here)
DECLARE @password NVARCHAR(128), @rebuild BIT;
SELECT @password = NULLIF(MasterKeyPassword, N'<CHANGE' + N'_ME>'), @rebuild = RebuildCertificate FROM #FastWrappersSettings;
DROP TABLE #FastWrappersSettings;

IF CERT_ID('FastWrappersCert') IS NULL AND @password IS NULL
    PRINT 'No certificate created: the password of the SETTINGS was not changed.';
ELSE
    EXEC dbo.CreateEncryptionCertificate
        @MasterKeyPassword = @password,
        @Rebuild = @rebuild;
GO

-- =====================================================================
-- STEP 9: Verification
-- =====================================================================

PRINT '';
PRINT '=====================================================================';
PRINT 'Installation Summary';
PRINT '=====================================================================';
PRINT '';

-- Check assembly
IF EXISTS (SELECT * FROM sys.assemblies WHERE name = 'FastWrappers_TSQL')
    PRINT '[OK] Assembly [FastWrappers_TSQL] is loaded';
ELSE
    PRINT '[ERROR] Assembly [FastWrappers_TSQL] is NOT loaded!';

-- Check function
IF EXISTS (SELECT * FROM sys.objects WHERE name = 'EncryptString' AND type = 'FS')
    PRINT '[OK] Function [dbo].[EncryptString] is created';
ELSE
    PRINT '[ERROR] Function [dbo].[EncryptString] is NOT created!';

IF EXISTS (SELECT * FROM sys.objects WHERE name = 'EncryptStringWithKey' AND type = 'FS')
    PRINT '[OK] Function [dbo].[EncryptStringWithKey] is created';
ELSE
    PRINT '[ERROR] Function [dbo].[EncryptStringWithKey] is NOT created!';

-- Check the certificate and the allowed directories
IF CERT_ID('FastWrappersCert') IS NOT NULL
    PRINT '[OK] Certificate [FastWrappersCert] exists';
ELSE
    PRINT '[TO DO] No certificate [FastWrappersCert]: dbo.EncryptStringWithKey needs one';

IF EXISTS (SELECT * FROM dbo.AllowedDirectories)
    PRINT '[OK] Table [dbo].[AllowedDirectories] is filled';
ELSE
    PRINT '[TO DO] Table [dbo].[AllowedDirectories] is empty: add the directories of FastTransfer and FastBCP';

-- Check FastTransfer stored procedure
IF EXISTS (SELECT * FROM sys.objects WHERE name = 'xp_RunFastTransfer_secure' AND type = 'PC')
    PRINT '[OK] Stored procedure [dbo].[xp_RunFastTransfer_secure] is created';
ELSE
    PRINT '[ERROR] Stored procedure [dbo].[xp_RunFastTransfer_secure] is NOT created!';

-- Check FastBCP stored procedure
IF EXISTS (SELECT * FROM sys.objects WHERE name = 'xp_RunFastBCP_secure' AND type = 'PC')
    PRINT '[OK] Stored procedure [dbo].[xp_RunFastBCP_secure] is created';
ELSE
    PRINT '[ERROR] Stored procedure [dbo].[xp_RunFastBCP_secure] is NOT created!';

-- Check roles
IF EXISTS (SELECT * FROM sys.database_principals WHERE name = 'FastTransfer_Executor' AND type = 'R')
    PRINT '[OK] Role [FastTransfer_Executor] is created';
ELSE
    PRINT '[ERROR] Role [FastTransfer_Executor] is NOT created!';

IF EXISTS (SELECT * FROM sys.database_principals WHERE name = 'FastBCP_Executor' AND type = 'R')
    PRINT '[OK] Role [FastBCP_Executor] is created';
ELSE
    PRINT '[ERROR] Role [FastBCP_Executor] is NOT created!';

PRINT '';
PRINT '=====================================================================';
PRINT 'Next Steps';
PRINT '=====================================================================';
PRINT '1. Add users to the executor roles:';
PRINT '   ALTER ROLE [FastTransfer_Executor] ADD MEMBER [YourUserName];';
PRINT '   ALTER ROLE [FastBCP_Executor] ADD MEMBER [YourUserName];';
PRINT '';
PRINT '2. Allow the directories of the programs:';
PRINT '   INSERT dbo.AllowedDirectories VALUES (N''D:\FastTransfer''), (N''D:\FastBCP'');';
PRINT '';
PRINT '3. Back up the certificate, then encrypt a password with it:';
PRINT '   SELECT dbo.EncryptStringWithKey(N''TestPassword'', N''Certificate'', N''FastWrappersCert'');';
PRINT '';
PRINT '4. Run a test migration with FastTransfer:';
PRINT '   EXEC dbo.xp_RunFastTransfer_secure @fastTransferDir = ''...'', ...';
PRINT '';
PRINT '5. Run a test export with FastBCP:';
PRINT '   EXEC dbo.xp_RunFastBCP_secure @fastBCPDir = ''...'', ...';
PRINT '';
PRINT '=====================================================================';
GO
