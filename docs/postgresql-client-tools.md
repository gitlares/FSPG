# PostgreSQL clients for the local macOS build

Run `Scripts/build-local-app.sh` on an Apple Silicon build machine with Xcode, CMake, pkg-config, Python 3, Bison and Flex. Allow network access for the first source download. The script verifies pinned SHA-256 hashes, builds arm64 clients targeting macOS 14.4, signs the nested tools, then signs the app ad hoc with hardened runtime. A plain Xcode build does not perform this packaging step. Build products stay local. Use a new output directory for each build. Set `PGTOOLS_WORK` to relocate the source cache and `DERIVED_DATA_PATH` to reuse Xcode build products.

The app and helpers contain only an arm64 slice. Rosetta has no x86_64 slice to run. Adding LSRequiresNativeExecution would duplicate that constraint today and would restrict translation if a future build shipped a universal binary. Build 40 leaves this key unset.

Build 41 contains PostgreSQL 15.20, 16.16, 17.12, 18.7 and 19.0. The versions identify client implementations. Opening a connection does not require the installed server to match a particular client build. For cloning, PostgreSQL documents that pg_dump refuses newer server majors and that restoring into an older major than the dump tool is not guaranteed. SequelPG therefore requires source ≤ dump ≤ destination, with a matching psql major. [PostgreSQL pg_dump compatibility notes](https://www.postgresql.org/docs/19/app-pgdump.html#APP-PGDUMP-NOTES)

## Package measurements

Build 41 with five client pairs occupies 112,504 KiB (109.87 MiB) on disk. Including PostgreSQL 15 added 9,456 KiB (9.23 MiB) over build 40.

On an M3 Pro, the build 40 Release app occupied 62,056 KiB before packaging and 103,048 KiB afterward (`du -sk`). The 40,992 KiB increase includes eight executables, trust roots, notices and code signatures. The comparable shared-library payload occupied 11,668 KiB but macOS rejected its ad-hoc-signed private libraries under hardened runtime. Static linking permits library validation to remain enabled.

The archive audit reads the linker maps, checks allowed archives and license texts, then inspects every helper with otool. The only dynamic dependencies observed were macOS libSystem and libz. OpenSSL, libpq and compression libraries link statically. Client licenses and the Mozilla CA license ship in Contents/Resources/ThirdPartyNotices.txt. The app menu opens the acknowledgments. Updating a pinned version requires reviewing its source and notices and rerunning the packaging tests.

## Verify on a clean Mac

1. Use an Apple Silicon Mac or VM running macOS 14.4 or later, without PostgreSQL clients or developer tools installed. Copy the entire locally signed app, and the public certificate of the isolated test CA. The server private key stays on the test server.
2. Run `codesign --verify --deep --strict /path/to/SequelPG.app`. Leave the client directory in Settings → Tools empty. Launch from Finder. A local ad-hoc build has no Developer ID or notarization.
3. Use two disposable PostgreSQL servers reachable from the VM. Choose File → Clone Database, select the two profiles, and enter a fresh destination name. Check row data and foreign keys after a same-major copy and a copy from 16 to 18. Try 18 to 16 and verify the target database was never created.
4. Repeat using Prefer, Require, Verify CA and Verify Full. For verified connections select the test CA. For Verify Full use the hostname in the server certificate. A different CA must fail verification.
5. Cancel while the destination is restoring a sizeable table or building an index. Reconnect to the newly created database and verify that the clone transaction left no copied objects.
6. Open the client acknowledgments from the app menu. Launch the helpers using `env -i /path/to/SequelPG.app/Contents/Helpers/pg_dump-16 --version`, repeating for each client and major.

Local regression coverage includes the fifteen supported version pairs, a cross-server 16 → 18 clone, 18 → 18 clones with four TLS modes, and cancellation while PostgreSQL was building an index. The integration tests check that the table created earlier in that transaction disappears. The packaged 15.20 clients were also exercised against isolated servers for 15 → 15 and 15 → 18 copies, checking rows and a foreign key. TLS verification used the local test CA. A clean Sonoma VM and a publicly issued server certificate were outside this run.
