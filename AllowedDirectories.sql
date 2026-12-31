-- Directories FastTransfer and FastBCP may be started from, subdirectories included.
-- Empty: any directory, except for the values encrypted with dbo.EncryptStringWithKey, which are refused.
CREATE TABLE [dbo].[AllowedDirectories]
(
	[DirectoryPath] [nvarchar](400) NOT NULL,
	CONSTRAINT [PK_AllowedDirectories] PRIMARY KEY ([DirectoryPath]),
	CONSTRAINT [CK_AllowedDirectories_FullPath] CHECK ([DirectoryPath] LIKE N'[A-Za-z]:\%' OR [DirectoryPath] LIKE N'\\_%')
);
GO

GRANT SELECT ON [dbo].[AllowedDirectories] TO [FastWrappers_KeyReader];
GO
