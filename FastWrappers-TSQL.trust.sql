-- =====================================================================
-- FastWrappers-TSQL 1.4.0 - Trust the CLR assembly
-- =====================================================================
-- For an installation with the .bak or the .dacpac (the .sql script does it itself):
--   .dacpac: run this script BEFORE the deployment
--   .bak:    run this script after the restore (or before)
-- TRUSTWORTHY stays OFF. Needs sysadmin (or CONTROL SERVER), SQL Server 2017 or later.
-- It can be run again. The hash is the one of the assembly of this release only.
-- =====================================================================
EXEC sp_configure 'show advanced options', 1;
RECONFIGURE;
GO

EXEC sp_configure 'clr enabled', 1;
RECONFIGURE;
GO

USE [master];
GO

-- Set to 1 to also trust the certificate that signs the assembly: the next versions signed with the same
-- certificate need no other step. It is wider than the hash: any assembly signed by this publisher is trusted.
DECLARE @TrustPublisher BIT = 0;

DECLARE @hash VARBINARY(64) = __ASSEMBLY_HASH__;
DECLARE @certificate VARBINARY(MAX) = __PUBLISHER_CERTIFICATE__; -- public part only, NULL when the build is not signed
DECLARE @sql NVARCHAR(MAX);

-- 1. Trust the assembly of this release
IF NOT EXISTS (SELECT * FROM sys.trusted_assemblies WHERE [hash] = @hash)
    EXEC sys.sp_add_trusted_assembly
        @hash = @hash,
        @description = N'FastWrappers_TSQL Assembly v1.4.0';
PRINT 'The assembly FastWrappers_TSQL v1.4.0 is trusted.';

-- 2. Remove the hashes of the other versions, except the one of the installed assembly
DECLARE @installedHash VARBINARY(64);
IF DATABASEPROPERTYEX(N'FastWrappers-TSQL', 'Status') = 'ONLINE'
    EXEC sys.sp_executesql N'
        SELECT @installedHash = HASHBYTES(''SHA2_512'', af.content)
        FROM [FastWrappers-TSQL].sys.assembly_files af
        JOIN [FastWrappers-TSQL].sys.assemblies a ON a.assembly_id = af.assembly_id
        WHERE a.name = ''FastWrappers_TSQL'' AND af.file_id = 1;',
        N'@installedHash VARBINARY(64) OUTPUT', @installedHash OUTPUT;

SET @sql = N'';
SELECT @sql += N'EXEC sys.sp_drop_trusted_assembly @hash = ' + CONVERT(NVARCHAR(200), [hash], 1) + N';' + CHAR(10)
FROM sys.trusted_assemblies
WHERE [description] LIKE N'FastWrappers[_]TSQL Assembly v%' AND [hash] <> @hash AND [hash] <> ISNULL(@installedHash, 0x);
EXEC sys.sp_executesql @sql;

-- 3. TRUSTWORTHY is not needed anymore
IF EXISTS (SELECT * FROM sys.databases WHERE name = N'FastWrappers-TSQL' AND is_trustworthy_on = 1 AND state = 0)
BEGIN
    ALTER DATABASE [FastWrappers-TSQL] SET TRUSTWORTHY OFF;
    PRINT 'TRUSTWORTHY set to OFF on FastWrappers-TSQL.';
END

-- 4. Optional: trust the publisher
IF @TrustPublisher = 1
BEGIN
    IF @certificate IS NULL
        THROW 50000, 'This build is not signed: @TrustPublisher = 1 cannot be used.', 1;

    DECLARE @thumbprint VARBINARY(32) = HASHBYTES('SHA1', @certificate), @name SYSNAME;
    SELECT @name = name FROM sys.certificates WHERE thumbprint = @thumbprint;
    IF @name IS NULL
    BEGIN
        SET @name = N'ArchitecturePerformance_' + CONVERT(NVARCHAR(8), SUBSTRING(@thumbprint, 1, 4), 2);
        SET @sql = N'CREATE CERTIFICATE ' + QUOTENAME(@name) + N' FROM BINARY = ' + CONVERT(NVARCHAR(MAX), @certificate, 1) + N';';
        EXEC sys.sp_executesql @sql;
    END

    -- A login made from a certificate cannot connect: it only carries the permission
    DECLARE @login SYSNAME;
    SELECT @login = p.name FROM sys.server_principals p JOIN sys.certificates c ON c.sid = p.sid WHERE c.thumbprint = @thumbprint;
    IF @login IS NULL
    BEGIN
        SET @login = @name;
        SET @sql = N'CREATE LOGIN ' + QUOTENAME(@login) + N' FROM CERTIFICATE ' + QUOTENAME(@name) + N';';
        EXEC sys.sp_executesql @sql;
    END
    SET @sql = N'GRANT UNSAFE ASSEMBLY TO ' + QUOTENAME(@login) + N';';
    EXEC sys.sp_executesql @sql;
    PRINT 'The publisher certificate is trusted: ' + @name;
END
GO
