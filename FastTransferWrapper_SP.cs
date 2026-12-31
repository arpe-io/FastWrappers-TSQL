
namespace FastWrapper
{

	using Microsoft.SqlServer.Server;
	using System;
	using System.Data;
	using System.Data.SqlTypes;
	using System.IO;

	public static class FastTransferCLR
	{

		// --------------------------------------------------------------------
		// 4) Fonction CLR : EncryptString
		// --------------------------------------------------------------------
		// Permet de renvoyer la version chiffrée (Base64) d’une chaîne en clair
		// à partir de T-SQL.
		// --------------------------------------------------------------------
		[SqlFunction]
		public static SqlString EncryptString(SqlString plainText)
		{
			if (plainText.IsNull) return SqlString.Null;
			string encrypted = KeyProvider.AesEncrypt(plainText.Value);
			return new SqlString(encrypted);
		}

		// Same with a certificate or an asymmetric key of the database (see ServerKey). The function is
		// dbo.EncryptStringWithKey: SSDT generates a second one, with the name of this method, in the .dacpac.
		[SqlFunction(DataAccess = DataAccessKind.Read)]
		public static SqlString EncryptWithKey(SqlString plainText, SqlString encoderType, SqlString keyName)
		{
			if (plainText.IsNull) return SqlString.Null;
			return new SqlString(ServerKey.Encrypt(plainText.Value, encoderType.IsNull ? null : encoderType.Value, keyName.IsNull ? null : keyName.Value));
		}


		// --------------------------------------------------------------------
		// RunFastTransfer_Secure :
		// Toutes les valeurs sensibles (password, connectString) sont
		// toujours passées en version chiffrée (Base64).
		// On déchiffre avant la logique de construction + exécution du binaire.
		// --------------------------------------------------------------------
		[SqlProcedure]
		public static void RunFastTransfer_Secure(
			SqlString fastTransferDir,

			// 2) Source Connection 
			SqlString sourceConnectionType,
			SqlString sourceConnectStringSecure,   // chiffré
			SqlString sourceServer,
			SqlString sourceDSN,
			SqlString sourceProvider,
			SqlBoolean isSourceTrusted,
			SqlString sourceUser,
			SqlString sourcePasswordSecure,        // chiffré
			SqlString sourceDatabase,

			// 3) Source Infos
			SqlString fileInput,
			SqlString query,
			SqlString sourceSchema,
			SqlString sourceTable,

			// 4) Target Connection 
			SqlString targetConnectionType,
			SqlString targetConnectStringSecure,   // chiffré
			SqlString targetServer,
			SqlBoolean isTargetTrusted,
			SqlString targetUser,
			SqlString targetPasswordSecure,        // chiffré
			SqlString targetDatabase,

			// 5) Target Infos
			SqlString targetSchema,
			SqlString targetTable,
			SqlString loadMode,
			SqlInt32 batchSize,
			SqlBoolean useWorkTables,

			// 6) Advanced
			SqlString method,
			SqlString distributeKeyColumn,
			SqlString dataDrivenQuery,
			SqlInt32 degree,
			SqlString mapMethod,

			// 7) Logging
			SqlString runId,
			SqlString settingsFile,
			SqlBoolean debug,
			SqlBoolean noBanner,

			// 8) License (optional, can be null or empty if not required
			SqlString license,
			SqlString loglevel,

			// 9) Target table creation (loadMode = Create, FastTransfer >= 1.1)
			SqlString inferDataType

		)
		{
			CliRunner.CheckNotTruncated(query, "query", "put the query in a file and use fileInput");
			CliRunner.CheckNotTruncated(dataDrivenQuery, "dataDrivenQuery", "use a view or a table");
			CliRunner.CheckNotTruncated(license, "license", "use the path or the URL of the license file");

			// Decrypt the sensitive values (a secret reference {secret:<store>:<path>} is passed as is)
			string sourceConnectString = CliRunner.DecryptSecure(sourceConnectStringSecure.IsNull ? null : sourceConnectStringSecure.Value, "sourceConnectStringSecure");
			string sourcePassword = CliRunner.DecryptSecure(sourcePasswordSecure.IsNull ? null : sourcePasswordSecure.Value, "sourcePasswordSecure");
			string targetConnectString = CliRunner.DecryptSecure(targetConnectStringSecure.IsNull ? null : targetConnectStringSecure.Value, "targetConnectStringSecure");
			string targetPassword = CliRunner.DecryptSecure(targetPasswordSecure.IsNull ? null : targetPasswordSecure.Value, "targetPasswordSecure");

			bool usesServerKey = false;
			foreach (SqlString secure in new[] { sourceConnectStringSecure, sourcePasswordSecure, targetConnectStringSecure, targetPasswordSecure })
				usesServerKey |= !secure.IsNull && ServerKey.IsEncrypted(secure.Value);

			RunFastTransferInternal(
			usesServerKey,
			fastTransferDir,
			sourceConnectionType,
			sourceConnectString,
			sourceServer,
			sourceDSN,
			sourceProvider,
			isSourceTrusted,
			sourceUser,
			sourcePassword,
			sourceDatabase,
			fileInput,
			query,
			sourceSchema,
			sourceTable,
			targetConnectionType,
			targetConnectString,
			targetServer,
			isTargetTrusted,
			targetUser,
			targetPassword,
			targetDatabase,
			targetSchema,
			targetTable,
			loadMode,
			batchSize,
			useWorkTables,
			method,
			distributeKeyColumn,
			dataDrivenQuery,
			degree,
			mapMethod,
			runId,
			settingsFile,			
			debug,
			noBanner,
			license,
			loglevel,
			inferDataType
			);
		}

		private static void RunFastTransferInternal(
		bool usesServerKey,             // a value was encrypted with a key of the server: the directory must be in dbo.AllowedDirectories
		SqlString fastTransferDir,		// 1) FastTransfer Binary Directory/Path e.g. ".\" or "C:\\tools\\MyFastTransfer" or "./fasttransfer"
		SqlString sourceConnectionType, // see validSourceTypes
		SqlString sourceConnectString,	// if provided, we skip server/user/password/etc.
		SqlString sourceServer,			// e.g. "Host", "Host:Port", "Host\\Instance", "Host:Port/TNSService". backup_mssql, backup_rman : directory of the backup files
		SqlString sourceDSN,            // optional DSN name, if using ODBC
		SqlString sourceProvider,       // optional, for OLEDB only
		SqlBoolean isSourceTrusted,
		SqlString sourceUser,           // backup_mssql : private key file of an encrypted backup
		SqlString sourcePassword,       // backup_mssql : password of the private key file
		SqlString sourceDatabase,       // backup_mssql, backup_rman : names or patterns of the backup files, separated by ;
		SqlString fileInput,            // e.g. "C:\\path\\to\\file.sql"
		SqlString query,                // e.g. "SELECT * FROM table"
		SqlString sourceSchema,         // e.g. "dbo" . Required by the methods Physical and DBPartition
		SqlString sourceTable,          // e.g. "MyTable" . Required by the methods Physical and DBPartition
		SqlString targetConnectionType, // see validTargetTypes
		SqlString targetConnectString,
		SqlString targetServer,
		SqlBoolean isTargetTrusted,
		SqlString targetUser,
		SqlString targetPassword,
		SqlString targetDatabase,
		SqlString targetSchema,         // Mandatory. eg "public"
		SqlString targetTable,          // Mandatory. eg "CopyTable"
		SqlString loadMode,             // "Append", "Truncate" or "Create" (FastTransfer >= 1.1 : creates the target table when it does not exist, truncates it when it exists)
		SqlInt32 batchSize,             // e.g. 130000
		SqlBoolean useWorkTables,       // use staging work tables before final insert
		SqlString method,               // distribution method for parallelism :"None", "Random", "DataDriven", "DBPartition", "RangeId", "Ntile", "Timepartition", "Physical" (FastTransfer >= 1.0). "Ctid", "Rowid", "Physloc", "NZDataSlice" are deprecated since FastTransfer 1.0
		SqlString distributeKeyColumn,  // required if method in ["Random","DataDriven","RangeId","Ntile","Timepartition"]. For Timepartition : (datecolumn,year) | (datecolumn,year,month) | (datecolumn,year,month,day) | (datecolumn,year,week)
		SqlString dataDrivenQuery,      // custom query for DataDriven method returning distinct values for distribution
		SqlInt32 degree,                // concurrency degree if method != "None" useless if method = "None" should be != 1, can be less than 0 for dynamic degree (based on cpucount on the platform where FastTransfer is running. -2 = CpuCount/2)
		SqlString mapMethod,            // "Position"(default) or "Name" (Automatic mapping of columns based on names (case insensitive) with tolerance on the order of columns. Non present columns in source or target are ignored. Name may mot be available for all target types (see doc))
		SqlString runId,                // a run identifier for logging (can be a string for grouping or a unique identifier). Guid is used if not provide
		SqlString settingsFile,         // path for a custom FastTransfer_Settings.json file, for custom logging		
		SqlBoolean debug,               // if true, prints the command line (secrets masked) and the output of FastTransfer
		SqlBoolean noBanner,            // suppress FastTransfer banner and version information at startup
		SqlString license,              // license key file or url for FastTransfer (optional, can be null or empty if not required)
		SqlString loglevel,             // optional, can be "error", "warning", "information", "debug", "verbose" (default is "information")
		SqlString inferDataType         // "fast" (default), "best" or "allvarchar" : column types of the table created by loadMode "Create"
			)
		
		{
			// --------------------------------------------------------------------
			// Convert SqlTypes to .NET types
			// --------------------------------------------------------------------
			string exeDir = fastTransferDir.IsNull ? null : fastTransferDir.Value.Trim();
			string srcConnType = sourceConnectionType.IsNull ? null : sourceConnectionType.Value.Trim().ToLowerInvariant();
			string srcConnStr = sourceConnectString.IsNull ? null : sourceConnectString.Value.Trim();

			string srcServerVal = sourceServer.IsNull ? null : sourceServer.Value.Trim();
			string srcDsn = sourceDSN.IsNull ? null : sourceDSN.Value.Trim();
			string srcProvider = sourceProvider.IsNull ? null : sourceProvider.Value.Trim();
			bool srcTrusted = !isSourceTrusted.IsNull && isSourceTrusted.Value;
			string srcUserVal = sourceUser.IsNull ? null : sourceUser.Value.Trim();
			string srcPasswordVal = sourcePassword.IsNull ? null : sourcePassword.Value.Trim();
			string srcDatabaseVal = sourceDatabase.IsNull ? null : sourceDatabase.Value.Trim();

			string fileInputVal = fileInput.IsNull ? null : fileInput.Value.Trim();
			string queryVal = query.IsNull ? null : query.Value.Trim();
			string srcSchemaVal = sourceSchema.IsNull ? null : sourceSchema.Value.Trim();
			string srcTableVal = sourceTable.IsNull ? null : sourceTable.Value.Trim();

			string tgtConnType = targetConnectionType.IsNull ? null : targetConnectionType.Value.Trim().ToLowerInvariant();
			string tgtConnStr = targetConnectString.IsNull ? null : targetConnectString.Value.Trim();

			string tgtServerVal = targetServer.IsNull ? null : targetServer.Value.Trim();
			bool tgtTrusted = !isTargetTrusted.IsNull && isTargetTrusted.Value;
			string tgtUserVal = targetUser.IsNull ? null : targetUser.Value.Trim();
			string tgtPasswordVal = targetPassword.IsNull ? null : targetPassword.Value.Trim();
			string tgtDatabaseVal = targetDatabase.IsNull ? null : targetDatabase.Value.Trim();

			string tgtSchemaVal = targetSchema.IsNull ? null : targetSchema.Value.Trim();
			string tgtTableVal = targetTable.IsNull ? null : targetTable.Value.Trim();
			string loadModeVal = loadMode.IsNull ? null : loadMode.Value.Trim();
			int? batchSizeVal = batchSize.IsNull ? (int?)null : batchSize.Value;
		bool useWorkTablesVal = !useWorkTables.IsNull && useWorkTables.Value;

		string methodVal = method.IsNull ? null : method.Value.Trim();
		string distKeyColVal = distributeKeyColumn.IsNull ? null : distributeKeyColumn.Value.Trim();
		string dataDrivenQueryVal = dataDrivenQuery.IsNull ? null : dataDrivenQuery.Value.Trim();
		int? degreeVal = degree.IsNull ? (int?)null : degree.Value;
		string mapMethodVal = mapMethod.IsNull ? null : mapMethod.Value.Trim();

		string runIdVal = runId.IsNull ? null : runId.Value.Trim();
		string settingsFileVal = settingsFile.IsNull ? null : settingsFile.Value.Trim();

		bool debugVal = !debug.IsNull && debug.Value ? true : false;
		bool noBannerVal = !noBanner.IsNull && noBanner.Value;
		// If license is provided, it can be null or empty if not required
			string licenseVal = license.IsNull ? null : license.Value.Trim();

			string inferDataTypeVal = inferDataType.IsNull ? null : inferDataType.Value.Trim();

			// Default loglevel to "information"
			string loglevelVal = "information";
			// If provided, validate loglevel
			if (!loglevel.IsNull)
			{
				string loglevelInput = loglevel.Value.Trim().ToLowerInvariant();
				string[] validLogLevels = { "error", "warning", "information", "debug", "verbose" };
				if (Array.IndexOf(validLogLevels, loglevelInput) < 0)
				{
					throw new ArgumentException($"Invalid loglevel: '{loglevelInput}'. Use 'error', 'warning', 'information', 'debug' or 'verbose'.");
				}
				loglevelVal = loglevelInput;
			}


			// --------------------------------------------------------------------
			// 1. Parameter Validation
			// --------------------------------------------------------------------

			if (string.IsNullOrWhiteSpace(exeDir))
			{
				throw new ArgumentException("fastTransferDir must be provided (directory containing the FastTransfer executable).");
			}

			// Validate SourceConnectionType
			string[] validSourceTypes = {
			"clickhouse", "duckdb", "duckdbstream", "hana", "mssql", "mysql",
			"nzsql", "odbc", "oledb", "oraodp", "pgcopy", "pgsql", "teradata",
			"adbc_mssql", "adbc_pgsql", "adbc_oracle", "adbc_netezza", "adbc_db2", "adbc_teradata", "adbc_informix",
			"backup_mssql", "backup_rman"};
			if (Array.IndexOf(validSourceTypes, srcConnType) < 0)
			{
				throw new ArgumentException($"Invalid SourceConnectionType: '{srcConnType}'. Possible values are {string.Join(", ", validSourceTypes)}.");
			}

			// Validate TargetConnectionType
			string[] validTargetTypes = {
			"clickhousebulk", "duckdb", "hanabulk", "msbulk", "mysqlbulk",
			"nzbulk", "orabulk", "oradirect", "pgcopy", "pgsql", "teradata",
			"adbc_mssql", "adbc_pgsql", "adbc_oracle", "adbc_netezza", "adbc_db2", "adbc_teradata", "adbc_informix"};
			if (Array.IndexOf(validTargetTypes, tgtConnType) < 0)
			{
				throw new ArgumentException($"Invalid TargetConnectionType: '{tgtConnType}'. Possible values are {string.Join(", ", validTargetTypes)}.");
			}

			// The pairing of the adbc_* and backup_* types is checked by FastTransfer, before anything runs.
			bool isAdbcTarget = tgtConnType.StartsWith("adbc_", StringComparison.Ordinal);

			// Backup sources (FastTransfer >= 1.1) : files read in place, with no database engine behind them.
			// sourceServer = directory of the backups, sourceDatabase = names or patterns of the files.
			bool isBackupSource = srcConnType == "backup_mssql" || srcConnType == "backup_rman";
			if (isBackupSource)
			{
				if (srcTrusted || !string.IsNullOrEmpty(srcDsn) || !string.IsNullOrEmpty(srcProvider))
				{
					throw new ArgumentException($"{srcConnType} reads files : isSourceTrusted, sourceDSN and sourceProvider cannot be used.");
				}
				// backup_mssql only : user/password = private key of an encrypted backup
				if (srcConnType == "backup_rman" && (!string.IsNullOrEmpty(srcUserVal) || !string.IsNullOrEmpty(srcPasswordVal)))
				{
					throw new ArgumentException("backup_rman does not use sourceUser or sourcePasswordSecure.");
				}
			}

			// Source: either use connect string or explicit params
			bool hasSrcConnString = !string.IsNullOrEmpty(srcConnStr);
			if (hasSrcConnString)
			{
				// If using connect string, no server/DSN/provider/trusted user/pwd/database
				if (!string.IsNullOrEmpty(srcServerVal) ||
					!string.IsNullOrEmpty(srcDatabaseVal) ||
					!string.IsNullOrEmpty(srcUserVal) ||
					!string.IsNullOrEmpty(srcPasswordVal) ||
					!string.IsNullOrEmpty(srcDsn))
				{
					throw new ArgumentException("When sourceConnectString is provided, do not supply server/DSN/credentials/database.");
				}
			}
			else
			{
				// Not using connect string: must provide server/DSN and database
				if (string.IsNullOrEmpty(srcServerVal) && string.IsNullOrEmpty(srcDsn))
				{
					throw new ArgumentException("Must provide either sourceServer or sourceDSN if sourceConnectString is NULL.");
				}
				// DuckDB sources: the server is the .duckdb file or :memory: (no database, no credentials)
				// DSN: it can hold the database and the credentials
				if (srcConnType != "duckdb" && srcConnType != "duckdbstream" && string.IsNullOrEmpty(srcDsn))
				{
					if (string.IsNullOrEmpty(srcDatabaseVal))
					{
						throw new ArgumentException("Must provide sourceDatabase when not using sourceConnectString.");
					}
					if (!srcTrusted && !isBackupSource)
					{
						if (string.IsNullOrEmpty(srcUserVal) || string.IsNullOrEmpty(srcPasswordVal))
						{
							throw new ArgumentException("Must provide sourceUser and sourcePassword when sourceTrusted = 0.");
						}
					}
				}
			}

			// SourceInfos: at least one of fileInput, query, or (schema+table)
			int sourceChoiceCount = 0;
			if (!string.IsNullOrEmpty(fileInputVal)) sourceChoiceCount++;
			if (!string.IsNullOrEmpty(queryVal)) sourceChoiceCount++;
			if (!string.IsNullOrEmpty(srcSchemaVal) && !string.IsNullOrEmpty(srcTableVal)) sourceChoiceCount++;
			if (sourceChoiceCount == 0)
			{
				throw new ArgumentException("You must supply at least one of fileInput, query, or (sourceSchema AND sourceTable).");
			}
			else
			{
				// SourceInfos: exactly one of fileInput or query (if provided) (table +schema is optional)
				int sourceChoiceCountfileandquery = 0;
				if (!string.IsNullOrEmpty(fileInputVal)) sourceChoiceCountfileandquery++;
				if (!string.IsNullOrEmpty(queryVal)) sourceChoiceCountfileandquery++;
				if (sourceChoiceCountfileandquery > 1)
				{
					throw new ArgumentException("You must supply only one of fileInput or query");
				}
			}


				// Target: either use connect string or explicit params
				bool hasTgtConnString = !string.IsNullOrEmpty(tgtConnStr);
			if (hasTgtConnString)
			{
				if (!string.IsNullOrEmpty(tgtServerVal) ||
					!string.IsNullOrEmpty(tgtDatabaseVal) ||
					!string.IsNullOrEmpty(tgtUserVal) ||
					!string.IsNullOrEmpty(tgtPasswordVal))
				{
					throw new ArgumentException("When targetConnectString is provided, do not supply server/credentials/database.");
				}
			}
			else
			{
				if (string.IsNullOrEmpty(tgtServerVal))
				{
					throw new ArgumentException("Must provide targetServer if targetConnectString is NULL.");
				}
				// DuckDB target: the server is the .duckdb file (no database, no credentials)
				if (tgtConnType != "duckdb")
				{
					if (string.IsNullOrEmpty(tgtDatabaseVal))
					{
						throw new ArgumentException("Must provide targetDatabase if targetConnectString is NULL.");
					}
					if (!tgtTrusted)
					{
						if (string.IsNullOrEmpty(tgtUserVal) || string.IsNullOrEmpty(tgtPasswordVal))
						{
							throw new ArgumentException("Must provide targetUser and targetPassword when targetTrusted = 0.");
						}
					}
				}
			}

			if (string.IsNullOrEmpty(tgtSchemaVal) || string.IsNullOrEmpty(tgtTableVal))
			{
				throw new ArgumentException("Must provide targetSchema and targetTable.");
			}

			// Advanced Parameters
			bool hasMethod = !string.IsNullOrEmpty(methodVal);
			if (hasMethod)
			{
				// Ctid, Rowid, Physloc and NZDataSlice: deprecated since FastTransfer 1.0, but Physical does not exist before
				string[] validMethods = { "None", "Random", "DataDriven", "DBPartition", "RangeId", "Ntile", "Timepartition", "Physical", "Ctid", "Rowid", "Physloc", "NZDataSlice" };
				string canonicalMethod = CliRunner.Canonical(methodVal, validMethods);
				if (canonicalMethod == null)
				{
					throw new ArgumentException($"Invalid method: '{methodVal}'. Possible values are {string.Join(", ", validMethods)}.");
				}
				methodVal = canonicalMethod;
				if (isBackupSource && methodVal != "None" && methodVal != "Physical")
				{
					throw new ArgumentException($"{srcConnType} accepts the methods None and Physical only, not {methodVal}.");
				}

				if (!methodVal.Equals("None"))
				{
					// If method in [Random, DataDriven, RangeId, Ntile, Timepartition], must have distributeKeyColumn
					if (methodVal.Equals("Random") ||
						methodVal.Equals("DataDriven") ||
						methodVal.Equals("RangeId") ||
						methodVal.Equals("Ntile") ||
						methodVal.Equals("Timepartition"))
					{
						if (string.IsNullOrEmpty(distKeyColVal))
						{
							throw new ArgumentException($"When method is '{methodVal}', you must provide --distributeKeyColumn.");
						}
					}

					if (!degreeVal.HasValue)
					{
						throw new ArgumentException("When specifying a method other than None, you must provide degree.");
					}
				}
			}

			bool hasMode = !string.IsNullOrEmpty(loadModeVal);
			if (hasMode)
			{
				string[] validModes = { "Append", "Truncate", "Create" };
				string canonicalMode = CliRunner.Canonical(loadModeVal, validModes);
				if (canonicalMode == null)
				{
					// FastTransfer also has Replace: it behaved like Append before 1.1, and is an alias of Create since
					throw new ArgumentException($"Invalid loadmode: '{loadModeVal}'. Possible values are {string.Join(", ", validModes)}.");
				}
				loadModeVal = canonicalMode;
			}

			bool hasMapMethod = !string.IsNullOrEmpty(mapMethodVal);
			if (hasMapMethod)
			{
				string[] validMapMethods = { "Position", "Name" };
				string canonicalMapMethod = CliRunner.Canonical(mapMethodVal, validMapMethods);
				if (canonicalMapMethod == null)
				{
					throw new ArgumentException($"Invalid mapMethod: '{mapMethodVal}'. Possible values are {string.Join(", ", validMapMethods)}.");
				}
				mapMethodVal = canonicalMapMethod;
			}

			if (!string.IsNullOrEmpty(inferDataTypeVal))
			{
				string[] validInferDataTypes = { "fast", "best", "allvarchar" };
				string canonicalInferDataType = CliRunner.Canonical(inferDataTypeVal, validInferDataTypes);
				if (canonicalInferDataType == null)
				{
					throw new ArgumentException($"Invalid inferDataType: '{inferDataTypeVal}'. Possible values are {string.Join(", ", validInferDataTypes)}.");
				}
				inferDataTypeVal = canonicalInferDataType;
			}

			// --------------------------------------------------------------------
			// 2. Build the path to the FastTransfer tool
			// --------------------------------------------------------------------
			// Ensure we have the actual EXE name or './fasttransfer' at the end
			string exePath = exeDir;
			// If not specifically ending with "FastTransfer.exe" or "fasttransfer",
			// try appending "FastTransfer.exe" automatically:
			// (an existing directory such as "D:\FastTransfer" is always a directory, even if it ends with "fasttransfer")
			if (Directory.Exists(exePath) ||
				(!exePath.EndsWith("FastTransfer.exe", StringComparison.OrdinalIgnoreCase) &&
				!exePath.EndsWith("fasttransfer", StringComparison.OrdinalIgnoreCase)))
			{
				if (!exePath.EndsWith("\\") && !exePath.EndsWith("/"))
				{
					exePath += Path.DirectorySeparatorChar;
				}
				exePath += "FastTransfer.exe";
			}
			exePath = AllowedDirectories.Check(exePath, usesServerKey);


			// --------------------------------------------------------------------
			// 3. Construct Command-Line Arguments
			// --------------------------------------------------------------------
			// The final invocation is: "exePath" <arguments>
			// Secret references: FastTransfer >= 1.2
			var args = new ArgumentLine(CliRunner.IsAtLeast(exePath, new Version(1, 2, 0)));

			args.Add("--sourceconnectiontype", srcConnType);

			// Source connection parameters
			if (hasSrcConnString)
			{
				args.AddSecret("--sourceconnectstring", srcConnStr);
			}
			else
			{
				// Either server or DSN
				if (!string.IsNullOrEmpty(srcServerVal))
				{
					args.Add("--sourceserver", srcServerVal);
					if (!string.IsNullOrEmpty(srcProvider))
						args.Add("--sourceprovider", srcProvider);
				}
				else
				{
					args.Add("--sourcedsn", srcDsn);
				}

				if (srcTrusted)
				{
					args.AddSwitch("--sourcetrusted");
				}
				else
				{
					if (!string.IsNullOrEmpty(srcUserVal))
						args.Add("--sourceuser", srcUserVal);
					if (!string.IsNullOrEmpty(srcPasswordVal))
						args.AddPassword("--sourcepassword", srcPasswordVal);
				}

				if (!string.IsNullOrEmpty(srcDatabaseVal))
					args.Add("--sourcedatabase", srcDatabaseVal);
			}

			// Source Infos
			if (!string.IsNullOrEmpty(fileInputVal))
				args.Add("--fileinput", fileInputVal);
			else if (!string.IsNullOrEmpty(queryVal))
				args.Add("--query", queryVal);

			if (!string.IsNullOrEmpty(srcTableVal) && !string.IsNullOrEmpty(srcSchemaVal))
			{
				args.Add("--sourceschema", srcSchemaVal);
				args.Add("--sourcetable", srcTableVal);
			}

			args.Add("--targetconnectiontype", tgtConnType);

			// Target connection parameters
			if (hasTgtConnString)
			{
				args.AddSecret("--targetconnectstring", tgtConnStr);
			}
			else
			{
				args.Add("--targetserver", tgtServerVal);

				if (tgtTrusted)
				{
					args.AddSwitch("--targettrusted");
				}
				else
				{
					if (!string.IsNullOrEmpty(tgtUserVal))
						args.Add("--targetuser", tgtUserVal);
					if (!string.IsNullOrEmpty(tgtPasswordVal))
						args.AddPassword("--targetpassword", tgtPasswordVal);
				}

				if (!string.IsNullOrEmpty(tgtDatabaseVal))
					args.Add("--targetdatabase", tgtDatabaseVal);
			}

			// Target Infos
			args.Add("--targetschema", tgtSchemaVal);
			args.Add("--targettable", tgtTableVal);
			if (hasMode)
				args.Add("--loadmode", loadModeVal);
			if (!string.IsNullOrEmpty(inferDataTypeVal))
				args.Add("--inferdatatype", inferDataTypeVal);
			// The ADBC drivers size their own batches: FastTransfer would only log a warning
			if (batchSizeVal.HasValue && !isAdbcTarget)
				args.Add("--batchsize", batchSizeVal.Value);
			if (useWorkTablesVal)
				args.AddSwitch("--useworktables");

			// Advanced Parameters
			if (hasMethod)
			{
				args.Add("--method", methodVal);
				if (methodVal != "None")
				{
					if (methodVal == "Random" || methodVal == "DataDriven" || methodVal == "RangeId" || methodVal == "Ntile" || methodVal == "Timepartition")
						args.Add("--distributeKeyColumn", distKeyColVal);
					args.Add("--degree", degreeVal.Value);
				}
			}
			if (!string.IsNullOrEmpty(dataDrivenQueryVal))
				args.Add("--datadrivenquery", dataDrivenQueryVal);
			if (hasMapMethod)
				args.Add("--mapmethod", mapMethodVal);

			// Log Parameters
			if (!string.IsNullOrEmpty(runIdVal))
				args.Add("--runid", runIdVal);
			if (!string.IsNullOrEmpty(settingsFileVal))
				args.Add("--settingsfile", settingsFileVal);
			if (!string.IsNullOrEmpty(licenseVal))
				args.AddLicense(licenseVal);
			args.Add("--loglevel", loglevelVal);
			if (noBannerVal)
				args.AddSwitch("--nobanner");

			if (debugVal)
			{
				CliRunner.Send($"FastWrappers-TSQL {WrapperVersions.Wrapper} (validated with FastTransfer {WrapperVersions.FastTransfer})" + Environment.NewLine);
				CliRunner.Send("FastTransfer Command " + exePath + " " + args.ToDisplay() + Environment.NewLine);
			}

			// --------------------------------------------------------------------
			// 4. Run FastTransfer
			// --------------------------------------------------------------------
			try
			{
				CliResult result = CliRunner.Run(exePath, args);
				int exitCode = result.ExitCode;

				if (debugVal)
					CliRunner.Send(result.StdOut);

				// Metrics logged at the end of the run
				// "Total time : Elapsed=xxx ms" (FastTransfer >= 0.18 also logs "Transfer time : Elapsed=xxx ms" before it)
				long totalRows = CliRunner.LastMetric(result.StdOut, @"Total rows\s*:\s*(\d+)");
				long totalColumns = CliRunner.LastMetric(result.StdOut, @"Total columns\s*:\s*(\d+)");
				long totalCells = CliRunner.LastMetric(result.StdOut, @"Total cells\s*:\s*(\d+)");
				long totalTime = CliRunner.LastMetric(result.StdOut, @"Total time\s*:\s*Elapsed\s*=\s*(\d+)\s*ms");

				// Send metrics to the SQL client as a table output added to the parameters (exepted the passwords and connect strings)
				SqlDataRecord record = new SqlDataRecord(
					new SqlMetaData("targetdatabase", SqlDbType.NVarChar, 128),
					new SqlMetaData("targetSchema", SqlDbType.NVarChar, 128),
					new SqlMetaData("targetTable", SqlDbType.NVarChar, 128),
					new SqlMetaData("TotalRows", SqlDbType.BigInt),
					new SqlMetaData("TotalColumns", SqlDbType.Int),
					new SqlMetaData("TotalCells", SqlDbType.BigInt),
					new SqlMetaData("TotalTimeMs", SqlDbType.BigInt),
					new SqlMetaData("Status", SqlDbType.Int),
					new SqlMetaData("StdErr", SqlDbType.NVarChar, -1) // -1 for max length (unlimited)
				);

				var errorMsg = string.Empty;
				if (exitCode != 0)
				{
					errorMsg = $"FastTransfer process failed with exit code {exitCode}. See stderr for details.";
					errorMsg += Environment.NewLine + CliRunner.Tail(result.StdOut, 3000);
				}

				record.SetString(0, tgtDatabaseVal ?? string.Empty);
				record.SetString(1, tgtSchemaVal ?? string.Empty);
				record.SetString(2, tgtTableVal ?? string.Empty);
				record.SetInt64(3, totalRows);
				record.SetInt32(4, (int)totalColumns);
				record.SetInt64(5, totalCells);
				record.SetInt64(6, totalTime);
				record.SetInt32(7, exitCode); // Status: 0 for success, non-zero for error
				record.SetString(8, errorMsg);

				SqlContext.Pipe.SendResultsStart(record);
				SqlContext.Pipe.SendResultsRow(record);
				SqlContext.Pipe.SendResultsEnd();

				if (!string.IsNullOrEmpty(result.StdErr))
				{
					CliRunner.Send("FastTransfer stderr:\r\n" + result.StdErr);
				}

				if (exitCode != 0)
				{
					throw new Exception($"FastTransfer process returned exit code {exitCode}.");
				}
			}
			catch (Exception ex)
			{
				throw new Exception("Error invoking FastTransfer: " + ex.Message, ex);
			}
		}
	}

}