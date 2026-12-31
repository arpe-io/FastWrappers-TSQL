-- Encrypts a password or a connection string with a certificate or an asymmetric key of this database.
-- @encoderType: Certificate or AsymKey. Use DEFAULT for the certificate of dbo.CreateEncryptionCertificate.
CREATE FUNCTION [dbo].[EncryptStringWithKey](
	@plainText [nvarchar](4000),
	@encoderType [nvarchar](20) = N'Certificate',
	@keyName [nvarchar](128) = N'FastWrappersCert')
RETURNS [nvarchar](4000)
WITH EXECUTE AS N'FastWrappers_KeyReader'
AS EXTERNAL NAME [FastWrappers_TSQL].[FastWrapper.FastTransferCLR].[EncryptWithKey];
GO
