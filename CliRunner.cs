using Microsoft.SqlServer.Server;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

namespace FastWrapper
{
	// Command line of a CLI, built twice: the real one, and the one to display (secrets masked).
	internal sealed class ArgumentLine
	{
		// CreateProcess limit (32767 characters, final null included)
		private const int MaxLength = 32766;

		private readonly StringBuilder real = new StringBuilder();
		private readonly StringBuilder masked = new StringBuilder();
		private readonly bool readsSecrets;

		// Variables of the process, for the passwords that are not on the command line
		public readonly Dictionary<string, string> Variables = new Dictionary<string, string>();

		// readsSecrets: the CLI knows the secret references (see CliRunner.IsAtLeast)
		public ArgumentLine(bool readsSecrets)
		{
			this.readsSecrets = readsSecrets;
		}

		public void AddSwitch(string name)
		{
			Append(name, null, null);
		}

		public void Add(string name, string value)
		{
			string quoted = Quote(value);
			Append(name, quoted, quoted);
		}

		public void Add(string name, int value)
		{
			string text = value.ToString(System.Globalization.CultureInfo.InvariantCulture);
			Append(name, text, text);
		}

		public void AddSecret(string name, string value)
		{
			Append(name, Quote(value), "\"<hidden>\"");
		}

		// The command line of a process is visible to the other users of the machine: the password goes in a variable
		// of the process, named on the command line. A CLI too old to read it gets the password as before.
		public void AddPassword(string name, string value)
		{
			if (readsSecrets && !CliRunner.IsSecretReference(value))
			{
				string variable = "FASTWRAPPERS_PASSWORD_" + (Variables.Count + 1).ToString(System.Globalization.CultureInfo.InvariantCulture);
				Variables.Add(variable, value);
				value = "{secret:env:" + variable + "}";
			}
			AddSecret(name, value);
		}

		// --license takes a path, a URL or the content of the license: the content is masked.
		public void AddLicense(string value)
		{
			bool isContent = value.IndexOfAny(new[] { '\r', '\n' }) >= 0 || value.Length > 1000;
			if (isContent)
				AddSecret("--license", value);
			else
				Add("--license", value);
		}

		public string ToDisplay()
		{
			return masked.ToString();
		}

		public override string ToString()
		{
			return real.ToString();
		}

		public void CheckLength(string exePath)
		{
			// "exePath" arguments
			int length = exePath.Length + 3 + real.Length;
			if (length > MaxLength)
				throw new ArgumentException($"The command line has {length} characters, Windows accepts {MaxLength}. Put the query in a file and use the input file parameter.");
		}

		private void Append(string name, string realValue, string maskedValue)
		{
			if (real.Length > 0)
			{
				real.Append(' ');
				masked.Append(' ');
			}
			real.Append(name);
			masked.Append(name);
			if (realValue != null)
			{
				real.Append(' ').Append(realValue);
				masked.Append(' ').Append(maskedValue);
			}
		}

		// Quotes a value so that the process receives it unchanged (rules of CommandLineToArgvW):
		// a double quote is escaped, and so are the backslashes that precede a double quote or the end of the value.
		internal static string Quote(string value)
		{
			var quoted = new StringBuilder(value.Length + 2);
			quoted.Append('"');
			int backslashes = 0;
			foreach (char c in value)
			{
				if (c == '\\')
				{
					backslashes++;
					continue;
				}
				if (c == '"')
					quoted.Append('\\', 2 * backslashes + 1);
				else
					quoted.Append('\\', backslashes);
				backslashes = 0;
				quoted.Append(c);
			}
			quoted.Append('\\', 2 * backslashes);
			quoted.Append('"');
			return quoted.ToString();
		}
	}

	internal sealed class CliResult
	{
		public int ExitCode;
		public string StdOut;
		public string StdErr;
	}

	// What the FastTransfer and FastBCP wrappers share.
	internal static class CliRunner
	{
		// SqlPipe.Send(string) refuses a longer message
		private const int MaxMessageLength = 4000;

		// Runs the process and waits for its end. The process is killed when the wait is interrupted
		// (query cancelled, timeout of the client, KILL): it would otherwise go on loading data.
		public static CliResult Run(string exePath, ArgumentLine arguments)
		{
			arguments.CheckLength(exePath);

			var startInfo = new ProcessStartInfo
			{
				FileName = exePath,
				Arguments = arguments.ToString(),
				UseShellExecute = false,
				RedirectStandardOutput = true,
				RedirectStandardError = true,
				CreateNoWindow = true
			};
			foreach (KeyValuePair<string, string> variable in arguments.Variables)
				startInfo.EnvironmentVariables[variable.Key] = variable.Value;

			using (Process process = Process.Start(startInfo))
			{
				bool completed = false;
				try
				{
					// Both streams are read at the same time: the process blocks when the buffer of one of them is full.
					Task<string> stdout = process.StandardOutput.ReadToEndAsync();
					Task<string> stderr = process.StandardError.ReadToEndAsync();

					// Short waits: a query is cancelled when the thread comes back to managed code.
					while (!process.WaitForExit(250)) { }

					var result = new CliResult
					{
						StdOut = stdout.Result,
						StdErr = stderr.Result,
						ExitCode = process.ExitCode
					};
					completed = true;
					return result;
				}
				finally
				{
					if (!completed)
						Kill(process);
				}
			}
		}

		private static void Kill(Process process)
		{
			try
			{
				if (!process.HasExited)
					process.Kill();
			}
			catch (InvalidOperationException) { }              // already exited
			catch (System.ComponentModel.Win32Exception) { }   // exiting
		}

		// Sends a text to the client, in as many messages as needed.
		public static void Send(string text)
		{
			if (string.IsNullOrEmpty(text))
				return;
			for (int i = 0; i < text.Length; i += MaxMessageLength)
				SqlContext.Pipe.Send(text.Substring(i, Math.Min(MaxMessageLength, text.Length - i)));
		}

		// Last value of a metric in the logs, 0 when it is not found. The pattern has one group: the number.
		public static long LastMetric(string log, string pattern)
		{
			Match match = Regex.Match(log, pattern, RegexOptions.RightToLeft);
			return match.Success && long.TryParse(match.Groups[1].Value, out long value) ? value : 0;
		}

		public static string Tail(string text, int length)
		{
			return text.Length > length ? text.Substring(text.Length - length) : text;
		}

		// Whether the executable has this version or a later one. False when its version cannot be read.
		public static bool IsAtLeast(string exePath, Version minimum)
		{
			if (!File.Exists(exePath))
				return false;
			FileVersionInfo info = FileVersionInfo.GetVersionInfo(exePath);
			return new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart) >= minimum;
		}

		public static bool IsSecretReference(string value)
		{
			return value.StartsWith("{secret:", StringComparison.OrdinalIgnoreCase) && value.EndsWith("}", StringComparison.Ordinal);
		}

		// Value of a ...Secure parameter: encrypted by dbo.EncryptStringWithKey or dbo.EncryptString, or a secret
		// reference ({secret:<store>:<path>}), which holds no secret and is read by the CLI itself.
		public static string DecryptSecure(string value, string parameterName)
		{
			if (string.IsNullOrWhiteSpace(value))
				return null;
			string trimmed = value.Trim();
			if (IsSecretReference(trimmed))
				return trimmed;
			if (ServerKey.IsEncrypted(trimmed))
				return ServerKey.Decrypt(trimmed, parameterName);
			try
			{
				return KeyProvider.AesDecrypt(trimmed);
			}
			catch (Exception ex) when (ex is FormatException || ex is System.Security.Cryptography.CryptographicException)
			{
				throw new ArgumentException($"{parameterName} cannot be decrypted: pass the value returned by dbo.EncryptStringWithKey or dbo.EncryptString, or a secret reference {{secret:<store>:<path>}}.");
			}
		}

		// SQL Server cuts a longer value to the size of the parameter without an error, and a CLR procedure
		// cannot have an optional nvarchar(max) parameter: a full parameter is refused rather than run cut.
		public static void CheckNotTruncated(System.Data.SqlTypes.SqlString value, string parameterName, string advice)
		{
			const int parameterSize = 4000;
			if (!value.IsNull && value.Value.Length >= parameterSize)
				throw new ArgumentException($"{parameterName} is limited to {parameterSize - 1} characters, a longer value is cut by SQL Server: {advice}.");
		}

		// Value as the CLI spells it, whatever the case it is given in; null when it is not allowed.
		public static string Canonical(string value, string[] allowed)
		{
			return Array.Find(allowed, a => string.Equals(a, value, StringComparison.OrdinalIgnoreCase));
		}
	}
}
