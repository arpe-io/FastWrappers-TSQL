# Build and Release Workflow

[release.yml](release.yml) builds and validates the installation packages of FastWrappers-TSQL, and publishes them for each version.

## Triggers

| Event | Assembly signed | Packages validated | Workflow artifact | GitHub release |
|---|---|---|---|---|
| Pull request to `master` | No | Yes | Yes | No |
| Push to `master` | No | Yes | Yes | No |
| Tag `vX.Y.Z`, on a commit of `master` | Yes, after approval | Yes | Yes | Yes |

A change that touches only the documentation (`*.md`, `LICENSE.txt`, `.gitignore`) runs nothing, and a change of the site runs only [pages.yml](pages.yml).

## Packages

| File | Description | SQL Server |
|---|---|---|
| **FastWrappers-TSQL.sql** | Self-contained script with the assembly in hexadecimal. Installs or upgrades, and can be replayed | 2017+ |
| **FastWrappers-TSQL.bak** | Backup of the database, created with LocalDB 2019 | 2019+ |
| **FastWrappers-TSQL.dacpac** | Data-tier package, to publish with SqlPackage or Visual Studio | 2017+ |

| **FastWrappers-TSQL.trust.sql** | Enables CLR and trusts the assembly, for the `.bak` and the `.dacpac` | 2017+ |

The release also holds `SHA256SUMS`.

## Site

[pages.yml](pages.yml) publishes [site/](../../site) on https://arpe-io.github.io/FastWrappers-TSQL/. The pages are plain HTML and CSS. The files of the latest release are copied into `download/` at each deployment, and their version, size and SHA-256 replace the `@...@` placeholders ([site-downloads.ps1](../../scripts/site-downloads.ps1)): nothing to edit for a new version, unless its content changes. It runs after each release, when the site changes on `master`, or by hand.

## Signature

For a tag, the assembly is signed (Authenticode, SSL.com eSigner, certificate of Architecture & Performance) before the packages are made: the signature changes its hash. The `.dacpac` is then built again around the signed file (`/p:SignedAssembly=<path>`).

The secrets `SSL_ESIGNER_ES_USERNAME`, `SSL_ESIGNER_ES_PASSWORD`, `SSL_ESIGNER_CREDENTIAL_ID` and `SSL_ESIGNER_TOTP` are in the environment `release` (Settings > Environments). Only the tags `v*` can use it, and a reviewer must approve the run. Do not copy them to the repository or organization secrets: a workflow on any branch could then sign without approval.

The actions are pinned by commit. To update one, replace the SHA and the version in the comment.

When the certificate is renewed, the servers that trust the publisher (`@TrustPublisher = 1`) must run the trust script of the new version once. Say so in the release notes.

## What is checked

The logic is in [Build-Packages.ps1](../scripts/Build-Packages.ps1). Any failed check stops the workflow, so no release is published with a missing or broken package:

- the versions are aligned between the assembly, the project, the scripts, the README and the tag
- for a tag: the signature is valid, has a timestamp and is the one of Architecture & Performance
- the `.dacpac` deploys after the trust script, and the deployed assembly is the built one
- the `.bak` has a database version compatible with SQL Server 2019 (904)
- the `.sql` upgrades a `.bak` / `.dacpac` installation, can be replayed (members of the roles and grants are kept), and installs on a server without the database
- the `.sql` and the `.dacpac` create the same objects
- the certificate of the passwords: created only when the password is changed, kept by the next runs, created again with `@RebuildCertificate = 1`; the password reaches the program (a fake one) in a variable of its process, and only from an allowed directory
- the `.bak` can be restored, with the logical file names given in the README
- the assembly of a restored `.bak` is refused before the trust script, and runs after it (with the hash, then with the publisher certificate alone when the assembly is signed)
- `TRUSTWORTHY` is `OFF` and the CLR function `dbo.EncryptString` runs after each of these installations

FastTransfer and FastBCP are not available on the runner: the procedures are created and the CLR assembly is loaded, but no transfer or export is run. Before a release, run the integration tests on an instance where the new version is installed, with the binaries and a license:

```powershell
powershell -File tests\Test-Integration.ps1 -ServerInstance 'localhost\SS2025' -WorkDir D:\temp\fwit
```

## How to Create a New Release

### 1. Update the Version

Edit `WrapperVersions` in [Properties/AssemblyInfo.cs](../../Properties/AssemblyInfo.cs). It sets the assembly version and the versions printed by the wrappers with `@debug = 1`:
```csharp
public const string Wrapper = "x.y.z.0";
public const string FastTransfer = "<validated FastTransfer version>";
public const string FastBCP = "<validated FastBCP version>";
```

Then align the same version in:
- [FastWrappers_TSQL.sqlproj](../../FastWrappers_TSQL.sqlproj): `<DacVersion>x.y.z.0</DacVersion>`
- [FastWrappers-TSQL.sql](../../FastWrappers-TSQL.sql): script header and description of the trusted assembly
- [FastWrappers-TSQL.trust.sql](../../FastWrappers-TSQL.trust.sql): script header, description of the trusted assembly and message
- [xp_RunFastTransfer_secure.sql](../../xp_RunFastTransfer_secure.sql) and [xp_RunFastBCP_secure.sql](../../xp_RunFastBCP_secure.sql): header comments
- [samples/samples.sql](../../samples/samples.sql): header comment
- [README.md](../../README.md): compatibility table

### 2. Merge, then Tag

```bash
git tag vx.y.z
git push origin vx.y.z
```

### 3. Approve, then Verify the Release

1. Go to the **Actions** tab, open the run of the tag and approve the environment `release` (**Review deployments**)
2. Once completed, the release with the 3 packages and the trust script is in the **Releases** page

## Running it Locally

On a dedicated SQL Server instance (the script stops if the database exists, and it enables CLR):

```powershell
sqllocaldb create FWPackages -s
msbuild FastWrappers_TSQL.sqlproj /p:Configuration=Release "/p:Platform=Any CPU" /t:Rebuild
powershell -File .github\scripts\Build-Packages.ps1 -ServerInstance "(localdb)\FWPackages" -SqlPackage <path to SqlPackage.exe> -OutputDir <output directory> -MaxDatabaseVersion 0
sqllocaldb stop FWPackages
sqllocaldb delete FWPackages
```

`-MaxDatabaseVersion 0` disables the SQL Server 2019 check, for a local instance of another version.

## Troubleshooting

- **Versions are not aligned**: the message names the file to update (see step 1).
- **The tag does not match the version**: delete the tag, fix the version or the tag, and push it again.
- **The tag is not on master**: only a merged commit is signed. Delete the tag, merge, and tag the merge commit.
- **The signature fails**: nothing is published. Check the 4 secrets and the certificate on SSL.com, then run the failed jobs again.
- **The `.bak` is not compatible with SQL Server 2019**: the LocalDB instance is not a 2019 one, check the "Setup SQL Server 2019 (LocalDB)" step.
