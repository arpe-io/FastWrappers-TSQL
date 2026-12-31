# Build and Release Workflow

[release.yml](release.yml) builds and validates the installation script of FastWrappers-TSQL, and publishes it for each version.

## Triggers

| Event | Assembly signed | Script validated | Workflow artifact | GitHub release |
|---|---|---|---|---|
| Pull request to `master` | No | Yes | Yes | No |
| Push to `master` | No | Yes | Yes | No |
| Tag `vX.Y.Z`, on a commit of `master` | Yes, after approval | Yes | Yes | Yes |

A change that touches only the documentation (`*.md`, `LICENSE.txt`, `.gitignore`) runs nothing, and a change of the site runs only [pages.yml](pages.yml).

## Installation script

`FastWrappers-TSQL.sql` is the only installation file. It is made from the [template](../../FastWrappers-TSQL.sql), which holds all the SQL objects: the assembly, in hexadecimal, replaces `__ASSEMBLY_FROM_0X__`. The Visual Studio project only builds the assembly (its `.dacpac` is not used). The release also holds `SHA256SUMS`.

## Site

[pages.yml](pages.yml) publishes [site/](../../site) on https://arpe-io.github.io/FastWrappers-TSQL/. The pages are plain HTML and CSS. The script of the latest release is copied into `download/` at each deployment, and its version, size and SHA-256 replace the `@...@` placeholders ([site-downloads.ps1](../../scripts/site-downloads.ps1)): nothing to edit for a new version, unless its content changes. It runs after each release, when the site changes on `master`, or by hand.

## Signature

For a tag, the assembly is signed (Authenticode, SSL.com eSigner, certificate of Architecture & Performance) before the script is made: the signature changes its hash.

The secrets `SSL_ESIGNER_ES_USERNAME`, `SSL_ESIGNER_ES_PASSWORD`, `SSL_ESIGNER_CREDENTIAL_ID` and `SSL_ESIGNER_TOTP` are in the environment `release` (Settings > Environments). Only the tags `v*` can use it, and a reviewer must approve the run. Do not copy them to the repository or organization secrets: a workflow on any branch could then sign without approval.

The actions are pinned by commit. To update one, replace the SHA and the version in the comment.

## What is checked

The logic is in [Build-Packages.ps1](../scripts/Build-Packages.ps1). Any failed check stops the workflow, so no release is published with a missing or broken script:

- the versions are aligned between the assembly, the project, the scripts, the README and the tag
- for a tag: the signature is valid, has a timestamp and is the one of Architecture & Performance
- the script installs on a server without the database (SQL Server 2019)
- it upgrades an installation, including one made with the `.bak` or the `.dacpac` of 1.4.0 or before: the members of the roles are kept, one trusted hash is left
- after each run: the assembly is the built one, `TRUSTWORTHY` is `OFF`, the functions and the procedures run, and the roles have their permissions
- the certificate of the passwords: created only when the password is changed, kept by the next runs, created again with `@RebuildCertificate = 1`; the password reaches the program (a fake one) in a variable of its process, and only from an allowed directory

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
- [FastWrappers-TSQL.sql](../../FastWrappers-TSQL.sql): script header and description of the trusted assembly
- [samples/samples.sql](../../samples/samples.sql): header comment
- [README.md](../../README.md): compatibility table

### 2. Merge, then Tag

```bash
git tag vx.y.z
git push origin vx.y.z
```

### 3. Approve, then Verify the Release

1. Go to the **Actions** tab, open the run of the tag and approve the environment `release` (**Review deployments**)
2. Once completed, the release with the script is in the **Releases** page

## Running it Locally

On a dedicated SQL Server instance (the script stops if the database exists, and it enables CLR):

```powershell
sqllocaldb create FWPackages -s
msbuild FastWrappers_TSQL.sqlproj /p:Configuration=Release "/p:Platform=Any CPU" /t:Rebuild
powershell -File .github\scripts\Build-Packages.ps1 -ServerInstance "(localdb)\FWPackages" -OutputDir <output directory>
sqllocaldb stop FWPackages
sqllocaldb delete FWPackages
```

## Troubleshooting

- **Versions are not aligned**: the message names the file to update (see step 1).
- **The tag does not match the version**: delete the tag, fix the version or the tag, and push it again.
- **The tag is not on master**: only a merged commit is signed. Delete the tag, merge, and tag the merge commit.
- **The signature fails**: nothing is published. Check the 4 secrets and the certificate on SSL.com, then run the failed jobs again.
