-- User of the EXECUTE AS of the procedures and of EncryptStringWithKey. It has no login: nobody connects with it.
-- It alone can use the keys and read the allowed directories, so the callers need no permission on them.
CREATE USER [FastWrappers_KeyReader] WITHOUT LOGIN;
GO

-- A deployment of the .dacpac does not give it by itself: error 916 without it
GRANT CONNECT TO [FastWrappers_KeyReader];
GO
