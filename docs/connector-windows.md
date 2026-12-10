# Windows connector

The Windows connector sends the events of your Classic Outlook calendar from your own PC to Syncora, every hour, without a window. It applies your privacy settings on the PC: by default only availability (busy, free, out of office) and times leave it; subjects and locations are opt-in, and attendees, bodies and attachments are never read.

**The full guide is [connectors/windows/README.md](../connectors/windows/README.md).** This page is the short version.

## Requirements

- Windows 11, or Windows 10 version 1809 or later.
- **Classic Outlook** for Windows (New Outlook is not supported).
- Windows PowerShell 5.1 (every Windows 10 and 11 has it). No administrator rights.
- A Syncora account (contributor role), an Outlook Desktop source and a personal access token (`/settings/tokens`).

## Download and install

1. In the web app, open **Sources**, your source, and the **Windows** tab of **Connector setup**: it links to the download and shows the install command with your server and source id filled in.
2. Download `syncora-connector-windows-<version>.zip` and its `.sha256` file from the [latest release](https://github.com/marinoscar/syncora/releases/latest), check the hash, unblock and extract the ZIP.
3. In PowerShell, in the extracted folder:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1 -ServerUrl https://syncora.example.com -SourceId <source id>
   ```

   Paste the token when asked. The installer shows what would be sent, then schedules the connector.

Step by step, with what success looks like: [Quick start](../connectors/windows/README.md#quick-start).

## Everything else

| Topic | Section of the guide |
|---|---|
| How a run works | [How it works](../connectors/windows/README.md#how-it-works) |
| See exactly what would be sent (`-Test`) | [Test mode](../connectors/windows/README.md#test-mode) |
| Every `config.json` key, privacy recipes ("busy only", "subjects but no locations", "exclude a category", ...) | [Configuration](../connectors/windows/README.md#configuration) |
| First run, renewal and revocation of the token | [The personal access token](../connectors/windows/README.md#the-personal-access-token) |
| Running without a window: the installer, `Register-ScheduledTask`, `schtasks`, the Task Scheduler window, a one-off hidden run | [Running without a window](../connectors/windows/README.md#running-without-a-window) |
| Where the logs are, their format, `Get-SyncoraStatus.ps1` | [Logs and status](../connectors/windows/README.md#logs-and-status) |
| Exit codes and what to do | [Exit codes](../connectors/windows/README.md#exit-codes), [Troubleshooting](../connectors/windows/README.md#troubleshooting) |
| Upgrade, uninstall, remove the synced events | [Upgrade, uninstall and removing synced events](../connectors/windows/README.md#upgrade-uninstall-and-removing-synced-events) |
| What is read from Outlook, network, files | [Security and privacy details](../connectors/windows/README.md#security-and-privacy-details) |
| Questions | [FAQ](../connectors/windows/README.md#faq) |

## Reference

- The server API a connector uses (session call, snapshot schema, snapshot request, exit codes): [connector-api.md](connector-api.md).
- Why scheduled runs start through `conhost.exe --headless`: [decisions/connector-windowless-run.md](decisions/connector-windowless-run.md).
- Developing and releasing the connector: [connectors/windows/CONTRIBUTING.md](../connectors/windows/CONTRIBUTING.md).
