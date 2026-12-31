CREATE ROLE [FastTransfer_Executor]
GO

-- Grant permissions to the role : execute ont the stored procedure xp_RunFastTransfer
GRANT EXECUTE ON xp_RunFastTransfer_secure TO [FastTransfer_Executor];
GO

CREATE ROLE [FastBCP_Executor]
GO

-- Grant permissions to the role : execute ont the stored procedure xp_RunFastBCP
GRANT EXECUTE ON xp_RunFastBCP_secure TO [FastBCP_Executor];
GO

GRANT EXECUTE ON [dbo].[EncryptStringWithKey] TO [FastTransfer_Executor];
GO

GRANT EXECUTE ON [dbo].[EncryptStringWithKey] TO [FastBCP_Executor];
GO
