using Microsoft.SqlServer.Server;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlTypes;
using System.IO;
using System.Text.RegularExpressions;

namespace FastWrapper
{
	public static class FastBCPCLR
	{
		[SqlProcedure]
		public static void RunFastBCP_Secure(
			// Binary path
			SqlString fastBcpDir,

			// Connection infosa
			SqlString connectionType,          // clickhouse;hana;msoledbsql;mssql;mysql;nzcopy;nzoledb;nzsql;odbc;oledb;oraodp;pgcopy;pgsql;teradata;adbc_mssql;adbc_pgsql;adbc_oracle;adbc_netezza;adbc_teradata;backup_mssql;backup_rman
			SqlString sourceConnectStringEnc,  // chiffré (Base64) ; exclusif avec DSN/Provider/Server/User/Password/Trusted/Database
			SqlString sourcedsn,                     // DSN (exclusif avec Provider/Server)
			SqlString sourceprovider,                // OleDB sourceprovider (MSOLEDBSQL, NZOLEDB, …)
			SqlString sourceserver,                  // Server | Server\Instance | Server:Port (backup_mssql/backup_rman : répertoire des backups)
			SqlString sourceuser,                    // facultatif si Trusted (backup_mssql : fichier de la clé privée d'un backup chiffré)
			SqlString sourcepasswordEnc,             // chiffré (Base64) ; exclusif avec Trusted (backup_mssql : mot de passe de la clé privée)
			SqlBoolean trusted,                // exclusif avec User/Password
			SqlString sourcedatabase,          // obligatoire si pas de connectstring (backup_mssql/backup_rman : fichiers de backup, motifs * ? ou liste séparée par ;)
			SqlString applicationintent,       // ReadOnly (default) | ReadWrite (SQL Server & OLEDB only)

			// Sources infos
			SqlString inputFile,               // -F fileinput (optionnel) – exclusif avec query
			SqlString query,                   // -q query (optionnel) – exclusif avec fileinput
			SqlString sourceschema,            // optionnel
			SqlString sourcetable,             // optionnel

			// Output infos
			SqlString outputFile,              // -o fileoutput (optionnel)
			SqlString outputDirectory,         // -D directory (optionnel)

			// Format options
			SqlString delimiter,               // -d (default "|")
			SqlBoolean usequotes,              // -t (bool)
			SqlString dateformat,              // -f (default "yyyy-MM-dd")
			SqlString encoding,                // -e (default "UTF-8")
			SqlString decimalseparator,        // -n (default ",")
			SqlString parquetcompression,      // None;Snappy;Gzip;Lz4;Lz4Raw;Zstd (default Zstd)

			// Parallel options
			SqlInt32 degree,                   // -p (Default -2)
			SqlString method,                  // -m (DataDriven;DBPartition;None;Ntile;Physical;Random;RangeId;Timepartition) (Default None). Ctid;NZDataSlice;Physloc;Rowid are deprecated (use Physical)
			SqlString distributeKeyColumn,     // -c
			SqlString datadrivenquery,         // -Q (optionnel)
			SqlBoolean mergeDistributedFile,   // -M (bool) default True

			// Others
			SqlBoolean timestamped,            // -x
			SqlBoolean noheader,               // -h
			SqlString boolformat,              // -b automatic;true/false;1/0;t/f;
			SqlString runid,                   // -R
			SqlString traceparent,             // --traceparent (W3C traceparent for OpenTelemetry : 00-<32 hex>-<16 hex>-<2 hex>)
			SqlString settingsfile,            // -l (default FastBCP_Settings.json)
			SqlString config,                  // --config (YAML config file)
			SqlString cloudprofile,            // --cloudprofile
			SqlString license,                 // --license | --licence
			SqlString loglevel,                 // --loglevel Information|Debug
			SqlBoolean nobanner,               // --nobanner (suppress banner)
			SqlBoolean debug                   // --debug (output stdout to SQL client)
		)
		{
			// -----------------------------
			// 1) Extract and decrypt parameters
			// -----------------------------
			CliRunner.CheckNotTruncated(query, "query", "put the query in a file and use inputFile");
			CliRunner.CheckNotTruncated(datadrivenquery, "datadrivenquery", "use a view or a table");
			CliRunner.CheckNotTruncated(license, "license", "use the path or the URL of the license file");

			string binDir = fastBcpDir.IsNull ? null : fastBcpDir.Value.Trim();

			string connType = connectionType.IsNull ? null : connectionType.Value.Trim().ToLowerInvariant();

			string connectStringEnc = sourceConnectStringEnc.IsNull ? null : sourceConnectStringEnc.Value.Trim();
			string connectString = null;
			if (!string.IsNullOrEmpty(connectStringEnc))
				connectString = CliRunner.DecryptSecure(connectStringEnc, "sourceconnectStringSecure");

			string dsnVal = sourcedsn.IsNull ? null : sourcedsn.Value.Trim();
			string providerVal = sourceprovider.IsNull ? null : sourceprovider.Value.Trim();
			string serverVal = sourceserver.IsNull ? null : sourceserver.Value.Trim();

			string userVal = sourceuser.IsNull ? null : sourceuser.Value.Trim();
			string passwordEncVal = sourcepasswordEnc.IsNull ? null : sourcepasswordEnc.Value.Trim();
			string passwordVal = null;
			if (!string.IsNullOrEmpty(passwordEncVal))
				passwordVal = CliRunner.DecryptSecure(passwordEncVal, "sourcepasswordSecure");

			bool trustedVal = !trusted.IsNull && trusted.Value;

			string databaseVal = sourcedatabase.IsNull ? null : sourcedatabase.Value.Trim();
			string applicationintentVal = applicationintent.IsNull ? null : applicationintent.Value.Trim();

			string inputFileVal = inputFile.IsNull ? null : inputFile.Value.Trim();
			string queryVal = query.IsNull ? null : query.Value.Trim();
			string srcSchemaVal = sourceschema.IsNull ? null : sourceschema.Value.Trim();
			string srcTableVal = sourcetable.IsNull ? null : sourcetable.Value.Trim();

			string outFileVal = outputFile.IsNull ? null : outputFile.Value.Trim();
			string outDirVal = outputDirectory.IsNull ? null : outputDirectory.Value.Trim();

			string delimiterVal = delimiter.IsNull ? null : delimiter.Value.Trim();
			bool quotesVal = !usequotes.IsNull && usequotes.Value;
			string datefmtVal = dateformat.IsNull ? null : dateformat.Value.Trim();
			string encodingVal = encoding.IsNull ? null : encoding.Value.Trim();
			string decSepVal = decimalseparator.IsNull ? null : decimalseparator.Value.Trim();
			string parquetcompressionVal = parquetcompression.IsNull ? null : parquetcompression.Value.Trim();

			int? degreeVal = degree.IsNull ? (int?)null : degree.Value;
			string methodVal = method.IsNull ? null : method.Value.Trim();
			string distKeyCol = distributeKeyColumn.IsNull ? null : distributeKeyColumn.Value.Trim();
			string ddQuery = datadrivenquery.IsNull ? null : datadrivenquery.Value.Trim();
			bool mergeVal = !mergeDistributedFile.IsNull && mergeDistributedFile.Value;

			bool tsVal = !timestamped.IsNull && timestamped.Value;
			bool noheaderVal = !noheader.IsNull && noheader.Value;
			string boolfmtVal = boolformat.IsNull ? null : boolformat.Value.Trim();
			string runidVal = runid.IsNull ? null : runid.Value.Trim();
			string traceparentVal = traceparent.IsNull ? null : traceparent.Value.Trim();
			string settingsVal = settingsfile.IsNull ? null : settingsfile.Value.Trim();
			string configVal = config.IsNull ? null : config.Value.Trim();
			string cloudProfVal = cloudprofile.IsNull ? null : cloudprofile.Value.Trim();
			string licenseVal = license.IsNull ? null : license.Value.Trim();
			string loglevelVal = loglevel.IsNull ? null : loglevel.Value.Trim();
			bool nobannerVal = !nobanner.IsNull && nobanner.Value;
			bool debugVal = !debug.IsNull && debug.Value ? true : false;

			// -----------------------------
			// Validations
			// -----------------------------

			// Binaire
			if (string.IsNullOrWhiteSpace(binDir))
				throw new ArgumentException("fastBcpDir must be provided.");

			// Connection type
			string[] allowedConn = {
				"clickhouse","hana","msoledbsql","mssql","mysql",
				"nzcopy","nzoledb","nzsql","odbc","oledb","oraodp","pgcopy","pgsql","teradata",
				"adbc_mssql","adbc_pgsql","adbc_oracle","adbc_netezza","adbc_teradata",
				"backup_mssql","backup_rman"
			};
			if (Array.IndexOf(allowedConn, connType) < 0)
				throw new ArgumentException($"Invalid connectiontype '{connType}'. Possible values are {string.Join(", ", allowedConn)}.");

			// Backup sources (FastBCP >= 1.5) : files read in place, with no database engine behind them.
			// sourceserver = directory of the backups, sourcedatabase = names or patterns of the files.
			bool isBackupSource = connType == "backup_mssql" || connType == "backup_rman";
			if (isBackupSource)
			{
				if (trustedVal || !string.IsNullOrEmpty(dsnVal) || !string.IsNullOrEmpty(providerVal))
					throw new ArgumentException($"{connType} reads files : isTrusted, sourcedsn and sourceprovider cannot be used.");
				// backup_mssql only : user/password = private key of an encrypted backup, connect string = driver options
				if (connType == "backup_rman" &&
					(!string.IsNullOrEmpty(userVal) || !string.IsNullOrEmpty(passwordVal) || !string.IsNullOrEmpty(connectString)))
					throw new ArgumentException("backup_rman does not use sourceuser, sourcepassword or sourceconnectstring.");
			}

			// Parallel method (case insensitive, normalized to FastBCP casing)
			if (!string.IsNullOrEmpty(methodVal))
			{
				string[] allowedMethods = { "DataDriven", "DBPartition", "None", "Ntile", "Physical", "Random", "RangeId", "Timepartition" };
				string[] deprecatedMethods = { "Ctid", "NZDataSlice", "Physloc", "Rowid" };
				string canonical = Array.Find(allowedMethods, m => string.Equals(m, methodVal, StringComparison.OrdinalIgnoreCase));
				if (canonical == null)
				{
					canonical = Array.Find(deprecatedMethods, m => string.Equals(m, methodVal, StringComparison.OrdinalIgnoreCase));
					if (canonical == null)
						throw new ArgumentException($"Invalid method '{methodVal}'. Possible values are {string.Join(", ", allowedMethods)}.");
					SqlContext.Pipe.Send($"Warning: method '{canonical}' is deprecated in FastBCP, use 'Physical' instead.\r\n");
				}
				methodVal = canonical;
			}

			// Parquet compression
			if (!string.IsNullOrEmpty(parquetcompressionVal))
			{
				string[] allowedCompressions = { "None", "Snappy", "Gzip", "Lz4", "Lz4Raw", "Zstd" };
				string canonical = Array.Find(allowedCompressions, c => string.Equals(c, parquetcompressionVal, StringComparison.OrdinalIgnoreCase));
				if (canonical == null)
					throw new ArgumentException($"Invalid parquetcompression '{parquetcompressionVal}'. Possible values are {string.Join(", ", allowedCompressions)}.");
				parquetcompressionVal = canonical;
			}

			// DistinctGroupsCertification("N","P,S") → DSN XOR (Provider or Server)
			// => si DSN fourni, alors Provider & Server doivent être vides
			if (!string.IsNullOrEmpty(dsnVal))
			{
				if (!string.IsNullOrEmpty(providerVal) || !string.IsNullOrEmpty(serverVal))
					throw new ArgumentException("DSN cannot be used together with Provider or Server.");
			}

			// DistinctGroupsCertification("A","U,X") → Trusted XOR (User or Password)
			if (trustedVal && (!string.IsNullOrEmpty(userVal) || !string.IsNullOrEmpty(passwordVal)))
				throw new ArgumentException("trusted cannot be used together with sourceuser/password.");
			if (!isBackupSource && !trustedVal && (string.IsNullOrEmpty(userVal) || string.IsNullOrEmpty(passwordVal)) && string.IsNullOrEmpty(connectString))
				throw new ArgumentException("When not trusted and no connectstring, sourceuser and password are required.");

			// Exclusivity connectstring vs (sourcedsn/sourceprovider/sourceserver/sourceuser/password/trusted/sourcedatabase)
			if (!string.IsNullOrEmpty(connectString))
			{
				if (!string.IsNullOrEmpty(dsnVal) || !string.IsNullOrEmpty(providerVal) || !string.IsNullOrEmpty(serverVal) ||
					!string.IsNullOrEmpty(userVal) || !string.IsNullOrEmpty(passwordVal) || trustedVal || !string.IsNullOrEmpty(databaseVal))
				{
					throw new ArgumentException("sourceconnectstring is exclusive with sourcedsn/sourceprovider/sourceserver/sourceuser/password/trusted/sourcedatabase.");
				}
			}
			else
			{
				// mandatory sourcedatabase parameter
				if (string.IsNullOrEmpty(databaseVal))
					throw new ArgumentException("sourcedatabase is required when sourceconnectstring is not provided.");
				// DSN ou Server/Provider doivent couvrir la connectivité
				if (string.IsNullOrEmpty(dsnVal) && string.IsNullOrEmpty(serverVal))
					throw new ArgumentException("Either sourcedsn or sourceserver must be provided (when not using sourceconnectstring).");
			}

			// ArgumentGroupCertification("F,q", OneOrNoneUsed) → fileinput XOR query (ou aucun des deux)
			if (!string.IsNullOrEmpty(inputFileVal) && !string.IsNullOrEmpty(queryVal))
				throw new ArgumentException("fileinput and query are mutually exclusive.");

			// Sortie : au moins un des deux conseillé (fichier ou répertoire)
			if (string.IsNullOrEmpty(outFileVal) && string.IsNullOrEmpty(outDirVal))
				SqlContext.Pipe.Send("Warning: neither fileoutput nor directory provided; ensure your scenario is valid.\r\n");

			// -----------------------------
			// FastBCP path building
			// -----------------------------
			string exePath = binDir;
			// (an existing directory such as "D:\FastBCP" is always a directory, even if it ends with "fastbcp")
			if (Directory.Exists(exePath) ||
				(!exePath.EndsWith("FastBCP.exe", StringComparison.OrdinalIgnoreCase) &&
				!exePath.EndsWith("fastbcp", StringComparison.OrdinalIgnoreCase)))
			{
				if (!exePath.EndsWith("\\") && !exePath.EndsWith("/"))
					exePath += Path.DirectorySeparatorChar;
				exePath += "FastBCP.exe";
			}
			exePath = AllowedDirectories.Check(exePath, ServerKey.IsEncrypted(connectStringEnc) || ServerKey.IsEncrypted(passwordEncVal));

			// -----------------------------
			// Argument line building
			// -----------------------------
			// Secret references: FastBCP >= 1.8.1
			var args = new ArgumentLine(CliRunner.IsAtLeast(exePath, new Version(1, 8, 1)));

			// connection type
			if (!string.IsNullOrEmpty(connType))
				args.Add("--connectiontype", connType);

			// connectstring VS sourcedsn/sourceprovider/sourceserver/sourceuser/password/trusted/sourcedatabase
			if (!string.IsNullOrEmpty(connectString))
			{
				args.AddSecret("--sourceconnectstring", connectString);
			}
			else
			{
				if (!string.IsNullOrEmpty(dsnVal))
					args.Add("--sourcedsn", dsnVal);
				if (!string.IsNullOrEmpty(providerVal))
					args.Add("--sourceprovider", providerVal);
				if (!string.IsNullOrEmpty(serverVal))
					args.Add("--sourceserver", serverVal);

				if (trustedVal)
					args.AddSwitch("--sourcetrusted");
				else
				{
					if (!string.IsNullOrEmpty(userVal))
						args.Add("--sourceuser", userVal);
					if (!string.IsNullOrEmpty(passwordVal))
						args.AddPassword("--sourcepassword", passwordVal);
				}

				if (!string.IsNullOrEmpty(databaseVal))
					args.Add("--sourcedatabase", databaseVal);
			}

			// application intent (SQL Server & OLEDB only)
			if (!string.IsNullOrEmpty(applicationintentVal) && 
				(connType == "mssql" || connType == "oledb" || connType == "msoledbsql"))
			{
				string normalizedApplicationIntent = applicationintentVal.Trim();
				if (string.Equals(normalizedApplicationIntent, "ReadOnly", StringComparison.OrdinalIgnoreCase) ||
				    string.Equals(normalizedApplicationIntent, "ReadWrite", StringComparison.OrdinalIgnoreCase))
				{
					args.Add("--applicationintent", normalizedApplicationIntent);
				}
			}

			// decimal separator
			if (!string.IsNullOrEmpty(decSepVal))
				args.Add("--decimalseparator", decSepVal);

			// fileinput / query / schema-table
			if (!string.IsNullOrEmpty(inputFileVal))
				args.Add("--fileinput", inputFileVal);
			if (!string.IsNullOrEmpty(queryVal))
				args.Add("--query", queryVal);
			if (!string.IsNullOrEmpty(srcSchemaVal))
				args.Add("--sourceschema", srcSchemaVal);
			if (!string.IsNullOrEmpty(srcTableVal))
				args.Add("--sourcetable", srcTableVal);

			// Output
			if (!string.IsNullOrEmpty(outFileVal))
				args.Add("--fileoutput", outFileVal);
			if (!string.IsNullOrEmpty(outDirVal))
				args.Add("--directory", outDirVal);
			if (!string.IsNullOrEmpty(delimiterVal))
				args.Add("--delimiter", delimiterVal);
			if (quotesVal) args.Add("--quotes", "true"); // le parser accepte ValueArgument<bool>
			if (!string.IsNullOrEmpty(datefmtVal))
				args.Add("--dateformat", datefmtVal);
			if (!string.IsNullOrEmpty(encodingVal))
				args.Add("--encoding", encodingVal);

			// parquet compression
			if (!string.IsNullOrEmpty(parquetcompressionVal))
				args.Add("--parquetcompression", parquetcompressionVal);

			// Parallel options
			if (degreeVal.HasValue)
				args.Add("--paralleldegree", degreeVal.Value);
			if (!string.IsNullOrEmpty(methodVal))
				args.Add("--parallelmethod", methodVal);
			if (!string.IsNullOrEmpty(distKeyCol))
				args.Add("--distributekeycolumn", distKeyCol);
			if (!string.IsNullOrEmpty(ddQuery))
				args.Add("--datadrivenquery", ddQuery);
			// Merge
			args.Add("--merge", mergeVal ? "true" : "false");

			// Divers
			if (tsVal) args.AddSwitch("--timestamped");
			if (noheaderVal) args.AddSwitch("--noheader");
			if (!string.IsNullOrEmpty(boolfmtVal))
				args.Add("--boolformat", boolfmtVal);
			if (!string.IsNullOrEmpty(runidVal))
				args.Add("--runid", runidVal);
			if (!string.IsNullOrEmpty(traceparentVal))
				args.Add("--traceparent", traceparentVal);
			if (!string.IsNullOrEmpty(settingsVal))
				args.Add("--settingsfile", settingsVal);
			if (!string.IsNullOrEmpty(configVal))
				args.Add("--config", configVal);
			if (!string.IsNullOrEmpty(cloudProfVal))
				args.Add("--cloudprofile", cloudProfVal);
			if (!string.IsNullOrEmpty(licenseVal))
				args.AddLicense(licenseVal);
			if (!string.IsNullOrEmpty(loglevelVal))
				args.Add("--loglevel", loglevelVal);
			if (nobannerVal)
				args.AddSwitch("--nobanner");

			// Debug Display
			// (password, connect string and license content are masked)
			if (debugVal)
			{
				CliRunner.Send($"FastWrappers-TSQL {WrapperVersions.Wrapper} (validated with FastBCP {WrapperVersions.FastBCP})\r\n");
				CliRunner.Send("FastBCP Command:\r\n" + exePath + " " + args.ToDisplay() + "\r\n");
			}

			// -----------------------------
			// Execution
			// -----------------------------
			try
			{
				CliResult result = CliRunner.Run(exePath, args);
				int exitCode = result.ExitCode;
				string stdout = CliRunner.Tail(result.StdOut, 3000);

				if (debugVal)
					CliRunner.Send(result.StdOut);

				// Metrics logged at the end of the run
				long totalRows = CliRunner.LastMetric(result.StdOut, @"Total data rows\s*:\s*(\d+)");
				long totalColumns = CliRunner.LastMetric(result.StdOut, @"Total data columns\s*:\s*(\d+)");
				long totalCells = CliRunner.LastMetric(result.StdOut, @"Total cells\s*:\s*(\d+)");
				long totalTime = CliRunner.LastMetric(result.StdOut, @"Total time\s*:\s*Elapsed\s*=\s*(\d+)\s*ms");

				// Send metrics to the SQL client as a table output added to the parameters (exepted the passwords and connect strings)
				SqlDataRecord record = new SqlDataRecord(
					new SqlMetaData("sourcedatabase", SqlDbType.NVarChar, 1000), // Col0
					new SqlMetaData("source", SqlDbType.NVarChar, -1),          // Col1
					new SqlMetaData("TotalRows", SqlDbType.BigInt),             // Col2
					new SqlMetaData("TotalColumns", SqlDbType.Int),				// Col3
					new SqlMetaData("TotalCells", SqlDbType.BigInt),			// Col4
					new SqlMetaData("TotalTimeMs", SqlDbType.BigInt),			// Col5
					new SqlMetaData("Status", SqlDbType.Int),					// Col6
					new SqlMetaData("Directory", SqlDbType.NVarChar, -1),		// Col7
					new SqlMetaData("Files", SqlDbType.NVarChar, -1),			// Col8
					new SqlMetaData("StdOut", SqlDbType.NVarChar, -1),			// Col9
					new SqlMetaData("StdErr", SqlDbType.NVarChar, -1)			// Col10
				);

				var errorMsg = string.Empty;
				if (exitCode != 0)
				{
					errorMsg = $"FastBCP process failed with exit code {exitCode}. See stderr for details.";
					errorMsg += Environment.NewLine + stdout;
				}

				string source = "";
				// check if query is used then try if inputfile else sourcedatabase.schema.table
				if (!string.IsNullOrEmpty(queryVal))
				{
					source = queryVal;
				}
				else if (!string.IsNullOrEmpty(inputFileVal))
				{
					source = inputFileVal;
				}
				else
				{
					source = $"{databaseVal}.{srcSchemaVal}.{srcTableVal}";
				}

				// e.g. ".csv" → "\.csv" ; no output file (directory only) → any extension
				string extension = string.IsNullOrEmpty(outFileVal) ? @"\.\w+" : Regex.Escape(Path.GetExtension(outFileVal));
				string pattern = $@"into\s+(.+?{extension})\s";

				var matches = Regex.Matches(result.StdOut, pattern, RegexOptions.IgnoreCase);
				//For files extract multiple files if any from stdout and comma separate them

				List<string> files = new List<string>();

				foreach (Match match in matches)
				{
					if (match.Success)
					{
						files.Add(match.Groups[1].Value);
					}
				}

				// When merged, the chunk files are temporary : report the merged file instead
				// e.g. Prepare to Merge temporary files into "C:\\temp\\out\\file.csv"
				Match mergeMatch = Regex.Match(result.StdOut, @"Merge temporary files into\s+""([^""]+)""", RegexOptions.IgnoreCase);
				if (mergeMatch.Success)
				{
					files.Clear();
					files.Add(mergeMatch.Groups[1].Value.Replace(@"\\", @"\"));
				}
				string filestringlog = string.Join(", ", files);

				string logout = "";

				if (debugVal)
				{
					logout = "\r\nFastBCP stdout:\r\n" + stdout;
				}


				record.SetString(0, databaseVal ?? string.Empty);
				record.SetString(1, source ?? string.Empty);
				record.SetInt64(2, totalRows);
				record.SetInt32(3, (int)totalColumns);
				record.SetInt64(4, totalCells);
				record.SetInt64(5, totalTime);
				record.SetInt32(6, exitCode); // Status: 0 for success, non-zero for error
				record.SetString(7, outDirVal ?? string.Empty);
				record.SetString(8, filestringlog ?? string.Empty);
				record.SetString(9, logout ?? string.Empty);
				record.SetString(10, errorMsg ?? string.Empty);

				SqlContext.Pipe.SendResultsStart(record);
				SqlContext.Pipe.SendResultsRow(record);
				SqlContext.Pipe.SendResultsEnd();

				if (!string.IsNullOrEmpty(result.StdErr))
				{
					CliRunner.Send("FastBCP stderr:\r\n" + result.StdErr);
				}

				if (exitCode != 0)
				{
					throw new Exception($"FastBCP process returned exit code {exitCode}.");
				}
			}
			catch (Exception ex)
			{
				throw new Exception("Error invoking FastBCP: " + ex.Message, ex);
			}
		}
	}
}
