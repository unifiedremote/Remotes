WINDOWS SCREEN BEFORE FIRST SIGN-IN - OPT-IN PROTOTYPE

Status: draft integration example, related to unifiedremote/Remotes#197.
No change to Main/Screen is applied just by checking out this repository.
Developed with AI assistance; see VALIDATION.txt for observed results and gaps.

USE CASE

A Windows PC is elsewhere or has no local keyboard nearby. After a restart,
Unified Remote input can work while Screen remains on "Loading screen...".
This example supplies the physical console sign-in image before the first user
sign-in, so the owner can use existing Unified Remote input to sign in.
No automatic Windows sign-in or initial RDP connection is needed.
It does not cover BIOS, powered-off PCs or BitLocker before Windows starts.

The existing native Screen UI, mouse overlay and keyboard remain in use.
Normal desktop requests prefer the stock capture engine. Winlogon requests use
the companion's JPEG. A native capture failure can also use a fresh companion
image as fallback. The companion covers the primary display only.

The tester's practical workflow is to unlock Windows, close the iPhone app,
reopen it and open Screen again to regain the normal fast experience.
Return to native capture is intentional. Restarting the app is not intended to
be required; seamless transition needs device testing and further work.

FILES

Bridge.cs                 Native Windows companion source, no external libraries.
Screen.remote.lua.in      Tested Screen adapter template, includes hidden probes.
Build.ps1                 Compile x64 .NET Framework and run the synthetic test.
AdapterFiles.ps1          Guarded adapter backup, patching and exact restoration.
Setup.ps1                 Explicit administrator install/uninstall example.
Test.ps1                  Compile and exercise file/privilege guards in fixtures.
Test-Adapter.lua          Synthetic Lua routing tests, using mocked server APIs.
VALIDATION.txt            Reported device tests and separately observed tests.

The C# and Lua are the same source versions used by the reported working local
installation. Setup/rollback packaging is new; its limitations are separate.
No binaries, screen images, machine logs, credentials or exported tasks are
included. The stock Main/Screen metadata and layout are not replaced.

REQUIREMENTS AND BUILD

Windows x64; Unified Remote Server 3.13.0.2501 using the stock Screen adapter;
64-bit PowerShell 5.1 or 7; Windows .NET Framework v4 x64 compiler (csc.exe).
The installer pins the known stock remote.lua SHA-256 and refuses other versions
or local edits. It does not update an existing companion installation.
Build/test commands can be run as the normal user from this example directory:

    .\Build.ps1
    .\Test.ps1
    .\Test.ps1 -LuaCommand lua

Build.ps1 uses a fresh .build directory; use -OutputDirectory to choose another
fresh location for subsequent builds. Nothing in that directory is committed.
The optional Lua test command must accept script and template path arguments.
Lua 5.1+ is sufficient; it is not installed or downloaded by these scripts.
Omitting -LuaCommand explicitly skips routing tests rather than claiming a pass.
The synthetic GDI test needs an available Windows display context; it copies a
generated pixel in memory and encodes PNG/JPEG, without saving a screenshot.

INSTALLATION - REVIEW FIRST, NOT A PRODUCTION-READY INSTALLER

Do not run this installer over an existing working prototype. It deliberately
refuses existing product directories or a task with the same name. Preserve the
original deployment's rollback procedure instead of forcing an upgrade.

Use a reviewed checkout and an elevated 64-bit PowerShell window. First establish
secure, authorized Unified Remote access using the existing product settings.
Do not expose a secure-desktop capture through unauthenticated/untrusted access.
Select the SID of the account running the Unified Remote user-side reader.
By default, the script selects the account running the installer; when elevating
as a different administrator, explicitly pass the reader account SID instead.

    .\Setup.ps1 -Action Install -EnableSecureDesktopCapture

Optional override: -ReaderSid <SID-of-the-intended-reader-account>.
The installer does not change Unified Remote authentication or firewall settings.
It does not lock, disconnect, reboot the PC or restart the Unified Remote service.
Close/reopen Screen to reload its state. If the server has retained its old Lua
script, use its existing remote-reload mechanism at a convenient time.

The installer compiles into the protected program directory, backs up the stock
adapter, renders its data path, and registers/starts a SYSTEM startup task:

    ProgramFiles/UnifiedRemotePreloginBridge/Bridge.exe --broker
    Task name: Unified Remote Prelogin Bridge
    Account: LocalSystem; startup trigger; highest run level; IgnoreNew
    No execution time limit; restart up to three times, one minute apart

Code and data directories allow SYSTEM/Administrators full control and the
selected reader read/execute only. The reader can modify the viewer subdirectory
solely to signal activity. That file's content is never executed or interpreted
as a path. Ownership markers and adapter fingerprints are retained for rollback.

VERIFY WITHOUT REBOOTING

Inspect the startup task and broker/worker processes in an elevated session.
The broker should be in session 0 and the worker in the active physical console
session. ProgramData/UnifiedRemotePreloginBridge/native-status.txt should be
recent and contain OK plus desktop, dimensions, timestamp and JPEG digest.
Open the existing Screen remote and test its native keyboard/mouse UI.
Then, when safe, test locking/unlocking and a real restart before first sign-in.
Keep another recovery path available during experiments; do not interrupt work
or a transfer merely to complete these manual tests. Never publish captured data.

ROLLBACK

    .\Setup.ps1 -Action Uninstall

Run elevated. The script checks markers, links, task action and fingerprints,
restores the original Screen bytes, stops/removes its own task, waits for its
processes to exit and removes only its fixed product directories. Later edits
to Screen or unexpected links cause a refusal rather than being overwritten.
Other Unified Remote components and local watchdogs are not removed.
If an unexpected edit or failed restore blocks cleanup, keep the backup and
investigate; do not bypass the checks or remove directories by guessing paths.

ARCHITECTURE

SYSTEM broker in session 0
  -> WTSGetActiveConsoleSessionId
  -> duplicate broker's own SYSTEM token, set its console session ID
  -> CreateProcessAsUser, winsta0\default, suspended worker
  -> assign KILL_ON_JOB_CLOSE job, resume, supervise session/health
  -> fresh capture thread: OpenInputDesktop, SetThreadDesktop
  -> GDI DISPLAY DC, BitBlt, JPEG plus legacy health PNG/status
  -> protected frame/descriptor files -> Screen Lua -> native client protocol

There is no Winlogon injection/token theft, SwitchDesktop call, extra driver,
added network listener, keyboard logger or credential storage in the companion.
This uses GDI, not Desktop Duplication or Windows Graphics Capture.
The legacy PNG/status pair remains because the tested broker uses it for health.

The worker targets four captures/second while the activity file is recent and
one/second otherwise. It continues capturing while idle; this is not a promise
of four displayed frames/second or of native-like latency. Lua validates metadata
age within five seconds, dimensions, digest shape and image existence. It accepts
seconds or milliseconds timestamps. A route change requests a full native frame.
Freshness rejection does not guarantee immediate removal of an old client image.

SECURITY AND REMAINING INTEGRATION WORK

SYSTEM capture intentionally reaches across the ordinary user's desktop boundary.
Following the input desktop may expose secure UAC prompts as well as sign-in.
Remote authorization must therefore be reviewed as part of the feature, not
inferred from a successful capture. This example relies on existing Unified
Remote authorization and has no independent client authorization policy.

Images are plaintext files protected by ACLs. There is no intentional history,
but the latest frame may remain after a crash/forced termination. It can contain
sensitive visible information even though keystrokes are not logged.
Image and descriptor are replaced separately, not as one transaction; the Lua
reader checks digest shape but does not verify the JPEG bytes against that digest.
Resolution/session races, stale images on the client, privileged error handling,
resource limits and longer-run stability need review before general distribution.
The native producer permits larger dimensions than the Lua pixel cap; this is
a known resource-limit review item, not an assurance against large allocations.

Primary display only before sign-in. RDP, disconnected/fast-switched sessions,
multi-user access, HDR/DPI, multiple GPUs and all Windows builds are not certified.
A local watchdog workaround used during development is machine-specific and is
not included here. Broader compatibility, automatic recovery and a clean-VM
installation/uninstallation test remain required for a release-ready package.

Do not assume the public Lua repository is the final home for the native helper.
This opt-in example preserves the working source for review and reuse while the
maintainers decide whether to implement the behavior in the native Windows engine.
