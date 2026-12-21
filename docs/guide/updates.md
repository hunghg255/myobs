# Updates

myobs checks the latest release on GitHub, downloads the new version,
checks it and installs it. The new version runs the next time myobs
starts.

## Checking

- **Check for updates** (Settings → General) checks soon after start, then
  once a day.
- **Check now**, next to it, checks at once and opens the update dialog.
- A version found in the background waits in the status bar as
  **Update 0.2.0**. Nothing opens while you are live.
- **Skip this version**: background checks don't offer it again.

## Installing

1. **Install** downloads the new executable.
2. myobs checks its SHA-256 and its Ed25519 signature.
3. It puts the new executable in place of the running one.
4. **Restart now** starts it. While you stream or record, the button
   waits until you stop.

A file that fails a check is deleted, and the dialog says why:

| Message | Meaning |
|---|---|
| `ChecksumMismatch` | the download is not the file the manifest names |
| `BadSignature` | the manifest was not signed with myobs's key |
| `Unsigned` | the manifest has no signature |
| `HttpStatus` | GitHub or the network answered with an error |

On Windows, the running `myobs.exe` moves aside to `myobs.exe.old`, which
the next start deletes.

## Builds without a key

A build whose `src/update.pub` is empty installs nothing itself. It still
tells of a new version, and **Open release page** opens it on GitHub.

The signature, not GitHub, decides what installs: someone who could
publish a release without the key could not make myobs install it.

## Publishing a release

Once, make the key pair:

```bash
zig build release -- keygen ~/myobs-keys
```

- Put the printed public key in `src/update.pub` and commit it.
- Keep `update.key` out of the repository. Store it as the
  `MYOBS_UPDATE_KEY` secret of the GitHub repository.

For each release:

1. Set the version in `src/app.zig` and `build.zig.zon`.
2. Add a `## <version>` section to `CHANGELOG.md`: it becomes the release
   notes.
3. Push the tag `v<version>`.

The `release` workflow builds Linux x86_64 and Windows (64-bit and 32-bit),
signs them and publishes the release. Manifests are uploaded last.

To sign by hand:

```bash
zig build release -- sign --version 0.2.0 --out dist \
  linux-x86_64=zig-out/bin/myobs
```

`--base-url` serves the executables from a server of your own.
`MYOBS_UPDATE_URL` points a build at another manifest, for testing.
