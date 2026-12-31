CREATE PROCEDURE [dbo].[CreateEncryptionCertificate]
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
