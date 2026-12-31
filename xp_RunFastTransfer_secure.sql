/*
Wrapper for FastTransfer (FastWrappers-TSQL 1.4.0, validated with FastTransfer 1.3.0)

Sample usage
-- use dbo.EncryptStringWithKey (or dbo.EncryptString) to get the encrypted password

EXEC dbo.xp_RunFastTransfer_secure
	@fastTransferDir = 'D:\FastTransfer\latest',
    @sourceConnectionType = 'mssql',
	@sourceServer = 'localhost',
	@sourceUser = 'FastUser',
	@sourcePasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
	@sourceDatabase = 'tpch_test',
	@sourceSchema = 'dbo',
	@sourceTable = 'orders',
	@targetConnectionType = 'msbulk',
	@targetServer = 'localhost\SS2025',
	@targetUser = 'FastUser',
	@targetPasswordSecure = 'wi1/VHz9s+fp45186iLYYQ==',
	@targetDatabase = 'tpch_test',
	@targetSchema = 'dbo',
	@targetTable = 'orders_4_no_index',
	@loadmode = 'Truncate',
	@batchSize = 130000,
	@method = 'RangeId',
	@distributeKeyColumn = 'o_orderkey',
	@degree = 12,
	@mapmethod = 'Name',
	@runId = 'test_MSSQL_to_MSSQL_P12_RangeId',
	@debug=1,
	@loglevel='debug'
*/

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
	@method [nvarchar](50) = 'None',
	@distributeKeyColumn [nvarchar](1000) = NULL,
	@dataDrivenQuery [nvarchar](4000) = NULL,
	@degree [int] = 4,
	@mapmethod [nvarchar](50) = 'Position',
	@runId [nvarchar](255) = NULL,
	@settingsFile [nvarchar](4000) = NULL,
	@debug [bit] = 0,
	@noBanner [bit] = 0,
	@license [nvarchar](4000) = NULL,
	@loglevel nvarchar(50) = 'information',
	@inferDataType [nvarchar](20) = NULL
WITH EXECUTE AS N'FastWrappers_KeyReader'
AS
EXTERNAL NAME [FastWrappers_TSQL].[FastWrapper.FastTransferCLR].[RunFastTransfer_Secure]
GO
