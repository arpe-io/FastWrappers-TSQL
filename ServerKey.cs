using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace FastWrapper
{
	// Values encrypted with a certificate or an asymmetric key of the database: the key never leaves SQL Server.
	//
	//   {cert:<name>}<Base64>   or   {asymkey:<name>}<Base64>
	//
	// The Base64 part holds: version (1 byte), length of the encrypted keys (2 bytes), encrypted keys, IV (16 bytes),
	// text (AES-256-CBC), HMAC-SHA256 of all that precedes, the prefix included (32 bytes).
	// The AES and HMAC keys are random for each value, and encrypted by SQL Server with the certificate: RSA alone
	// takes too few characters for a connection string.
	internal static class ServerKey
	{
		private const string CertificatePrefix = "{cert:";
		private const string AsymKeyPrefix = "{asymkey:";
		private const byte FormatVersion = 1;
		private const int KeyLength = 32, IvLength = 16, MacLength = 32, HeaderLength = 3;

		// Size of the ...Secure parameters, less one: a full parameter may have been cut
		private const int MaxLength = 3999;

		public static bool IsEncrypted(string value)
		{
			if (value == null) return false;
			string trimmed = value.TrimStart();
			return trimmed.StartsWith(CertificatePrefix, StringComparison.OrdinalIgnoreCase)
				|| trimmed.StartsWith(AsymKeyPrefix, StringComparison.OrdinalIgnoreCase);
		}

		public static string Encrypt(string plainText, string encoderType, string keyName)
		{
			string type = (encoderType ?? string.Empty).Trim();
			bool isCertificate = type.Equals("Certificate", StringComparison.OrdinalIgnoreCase);
			if (!isCertificate && !type.Equals("AsymKey", StringComparison.OrdinalIgnoreCase))
				throw new ArgumentException($"Invalid encoderType: '{type}'. Possible values are Certificate, AsymKey.");
			string name = (keyName ?? string.Empty).Trim();
			if (name.Length == 0 || name.IndexOf('}') >= 0)
				throw new ArgumentException("keyName must be the name of a certificate or of an asymmetric key, without the character }.");

			byte[] keys = new byte[2 * KeyLength];
			byte[] iv = new byte[IvLength];
			using (var random = new RNGCryptoServiceProvider())
			{
				random.GetBytes(keys);
				random.GetBytes(iv);
			}
			string prefix = (isCertificate ? CertificatePrefix : AsymKeyPrefix) + name + "}";
			byte[] encryptedKeys = CallKey(isCertificate, name, keys, encrypt: true);

			using (var content = new MemoryStream())
			{
				content.WriteByte(FormatVersion);
				content.WriteByte((byte)(encryptedKeys.Length >> 8));
				content.WriteByte((byte)encryptedKeys.Length);
				content.Write(encryptedKeys, 0, encryptedKeys.Length);
				content.Write(iv, 0, iv.Length);
				using (Aes aes = CreateAes(keys, iv))
				using (ICryptoTransform encryptor = aes.CreateEncryptor())
				{
					byte[] text = Encoding.UTF8.GetBytes(plainText);
					byte[] cipher = encryptor.TransformFinalBlock(text, 0, text.Length);
					content.Write(cipher, 0, cipher.Length);
				}
				byte[] mac = ComputeMac(keys, prefix, content.ToArray(), (int)content.Length);
				content.Write(mac, 0, mac.Length);

				string result = prefix + Convert.ToBase64String(content.ToArray());
				if (result.Length > MaxLength)
					throw new ArgumentException($"The text is too long: its encrypted value has {result.Length} characters, the limit is {MaxLength}.");
				return result;
			}
		}

		public static string Decrypt(string value, string parameterName)
		{
			bool isCertificate = value.StartsWith(CertificatePrefix, StringComparison.OrdinalIgnoreCase);
			int end = value.IndexOf('}');
			int start = (isCertificate ? CertificatePrefix : AsymKeyPrefix).Length;
			string damaged = $"{parameterName} cannot be decrypted: the value is not complete, or was changed. Pass the value returned by dbo.EncryptStringWithKey.";
			if (end <= start)
				throw new ArgumentException(damaged);
			string prefix = value.Substring(0, end + 1);
			string name = value.Substring(start, end - start);

			byte[] content;
			try { content = Convert.FromBase64String(value.Substring(end + 1)); }
			catch (FormatException) { throw new ArgumentException(damaged); }

			if (content.Length < HeaderLength || content[0] != FormatVersion)
				throw new ArgumentException(damaged);
			int keysLength = (content[1] << 8) | content[2];
			int ivStart = HeaderLength + keysLength;
			int textStart = ivStart + IvLength;
			int macStart = content.Length - MacLength;
			if (macStart <= textStart)
				throw new ArgumentException(damaged);

			byte[] encryptedKeys = new byte[keysLength];
			Buffer.BlockCopy(content, HeaderLength, encryptedKeys, 0, keysLength);
			byte[] keys = CallKey(isCertificate, name, encryptedKeys, encrypt: false);
			if (keys == null || keys.Length != 2 * KeyLength)
				throw new ArgumentException($"{parameterName} cannot be decrypted with the {Describe(isCertificate, name)}: it was created again since the value was encrypted, the user {KeyReader} has no CONTROL permission on it, or the database comes from another server and its master key must be encrypted by the service master key of this one.");

			// Checked before the text is decrypted, in constant time
			byte[] mac = ComputeMac(keys, prefix, content, macStart);
			int difference = 0;
			for (int i = 0; i < MacLength; i++)
				difference |= mac[i] ^ content[macStart + i];
			if (difference != 0)
				throw new ArgumentException(damaged);

			byte[] iv = new byte[IvLength];
			Buffer.BlockCopy(content, ivStart, iv, 0, IvLength);
			using (Aes aes = CreateAes(keys, iv))
			using (ICryptoTransform decryptor = aes.CreateDecryptor())
				return Encoding.UTF8.GetString(decryptor.TransformFinalBlock(content, textStart, macStart - textStart));
		}

		// User of the EXECUTE AS of the procedures and of the function: it alone needs the permission on the keys.
		private const string KeyReader = "FastWrappers_KeyReader";

		private static string Describe(bool isCertificate, string name)
		{
			return (isCertificate ? "certificate '" : "asymmetric key '") + name + "'";
		}

		private static byte[] CallKey(bool isCertificate, string name, byte[] data, bool encrypt)
		{
			string id = isCertificate ? "CERT_ID(QUOTENAME(@name))" : "ASYMKEY_ID(QUOTENAME(@name))";
			string function = (encrypt ? "ENCRYPTBY" : "DECRYPTBY") + (isCertificate ? "CERT" : "ASYMKEY");
			using (var connection = new SqlConnection("context connection=true"))
			using (SqlCommand command = connection.CreateCommand())
			{
				connection.Open();
				command.CommandText = $"SELECT {id}, {function}({id}, @data)";
				command.Parameters.Add("@name", SqlDbType.NVarChar, 128).Value = name;
				command.Parameters.Add("@data", SqlDbType.VarBinary, 8000).Value = data;
				using (SqlDataReader reader = command.ExecuteReader())
				{
					reader.Read();
					if (reader.IsDBNull(0))
						throw new ArgumentException($"The {Describe(isCertificate, name)} does not exist in this database, or the user {KeyReader} has no CONTROL permission on it.");
					if (!reader.IsDBNull(1))
						return (byte[])reader.GetValue(1);
				}
			}
			if (encrypt)
				throw new ArgumentException($"SQL Server cannot encrypt with the {Describe(isCertificate, name)}.");
			return null;
		}

		private static Aes CreateAes(byte[] keys, byte[] iv)
		{
			byte[] key = new byte[KeyLength];
			Buffer.BlockCopy(keys, 0, key, 0, KeyLength);
			Aes aes = Aes.Create();
			aes.Mode = CipherMode.CBC;
			aes.Padding = PaddingMode.PKCS7;
			aes.Key = key;
			aes.IV = iv;
			return aes;
		}

		private static byte[] ComputeMac(byte[] keys, string prefix, byte[] content, int length)
		{
			byte[] key = new byte[KeyLength];
			Buffer.BlockCopy(keys, KeyLength, key, 0, KeyLength);
			byte[] header = Encoding.UTF8.GetBytes(prefix);
			byte[] data = new byte[header.Length + length];
			Buffer.BlockCopy(header, 0, data, 0, header.Length);
			Buffer.BlockCopy(content, 0, data, header.Length, length);
			using (var hmac = new HMACSHA256(key))
				return hmac.ComputeHash(data);
		}
	}

	// dbo.AllowedDirectories: the directories the executables may be started from, subdirectories included.
	// An empty table allows any directory, as before 1.4, except when a value is encrypted with a key of the server:
	// the caller chooses the directory, and would give the password to a program of their own.
	internal static class AllowedDirectories
	{
		public static string Check(string exePath, bool usesServerKey)
		{
			var allowed = new List<string>();
			using (var connection = new SqlConnection("context connection=true"))
			using (SqlCommand command = connection.CreateCommand())
			{
				connection.Open();
				command.CommandText = "SELECT DirectoryPath FROM dbo.AllowedDirectories";
				using (SqlDataReader reader = command.ExecuteReader())
					while (reader.Read())
						allowed.Add(reader.GetString(0));
			}

			if (allowed.Count == 0)
			{
				if (usesServerKey)
					throw new ArgumentException("A value encrypted with dbo.EncryptStringWithKey needs a list of allowed directories: an administrator must add the directory of the program to dbo.AllowedDirectories.");
				return exePath;
			}

			// The full path is the one compared and the one started: no .. nor relative path is left
			string fullPath = Path.GetFullPath(exePath);
			foreach (string directory in allowed)
			{
				string root = Path.GetFullPath(directory.Trim()).TrimEnd('\\') + "\\";
				if (fullPath.StartsWith(root, StringComparison.OrdinalIgnoreCase))
					return fullPath;
			}
			throw new ArgumentException($"The directory of '{fullPath}' is not allowed: an administrator must add it to dbo.AllowedDirectories.");
		}
	}
}
