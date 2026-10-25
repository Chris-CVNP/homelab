# Windows Local-Account Lockout Investigation

## Executive summary

This case study documents an unexpected lockout of the only interactive local
Windows account, `Master`, on workstation `STEELBYTE`. The user encountered the
lockout message on the first sign-in attempt of the day, even though the
password was believed to be correct.

Windows Security logs explain why: the account had already been locked at
**11:23:28 AM on September 17, 2026**, the previous day. Four Event 4625 records
with status `0xC000006D` and substatus `0xC000006A` occurred within the configured
48-hour reset window. The fourth failure and Event 4740 share the exact same
timestamp. The four caller processes were Microsoft Edge or Microsoft Edge
WebView2—not Winlogon—and the fourth request came from `msedgewebview2.exe`.

This rules out the later Roku network research as the cause of the lockout. It
also explains why a correct password could not sign in the next day: the
account was already in its 48-hour lockout period.

A warning system was then configured to watch for Events 4625 and 4740 involving
`Master`, and a recovery helper was created to clear the account's lockout flag.
Both were validated without weakening the four-attempt/48-hour policy and
without deliberately locking the machine's sole interactive account.

At **6:27:10 PM and 6:27:37 PM on September 18**, a controlled follow-up
observation produced two new warning popups immediately after Grammarly was
opened. Both popups reported `msedgewebview2.exe` from Grammarly's embedded
Edge WebView runtime and the wrong-password status pair `0xC000006D` /
`0xC000006A`. Event Viewer subsequently revealed a third WebView2 failure at
**6:21:36 PM** that did not produce an observed dialog. This live reproduction
materially strengthens the attribution to the Grammarly workflow while also
revealing a missed-alert condition in the original scheduled-task design.

The notification task originally used `MultipleInstancesPolicy=IgnoreNew` with
an execution-time limit of five minutes. Because a modal popup keeps its task
instance running, `IgnoreNew` can discard a later event while another warning
is open. The task was backed up and changed to `Parallel`; verification showed
the task enabled, `Parallel`, the original `PT5M` execution limit preserved,
and the backup XML present. The final shutdown gate then confirmed Grammarly
stopped, `BadPasswordCount=0`, and `AccountLocked=False`.

## Course relevance

This project demonstrates CVNP/IT support skills in:

- Windows Security event analysis and status-code interpretation;
- hexadecimal-to-decimal PID correlation;
- parent/child process tracing;
- differentiating BitLocker from Windows account authentication;
- PowerShell and Task Scheduler automation;
- safe validation under a single-account constraint; and
- verification and correction of AI-generated administrative commands.

## Environment and constraints

| Item | Value |
|---|---|
| Workstation | `STEELBYTE` |
| Interactive account | Local account `Master` |
| Alternate login | None intentionally configured |
| Account threshold | Four invalid attempts |
| Lockout duration | 2,880 minutes / 48 hours |
| Counter-reset window | 2,880 minutes / 48 hours |
| Disk protection | BitLocker/TPM, separate from account authentication |
| Security constraint | Do not weaken the threshold or lockout duration |
| Safety constraint | Do not intentionally lock the only interactive account |

## Reconstructed event timeline

All times below are local times displayed by Event Viewer.

| Sequence | Time | Event | Caller | PID hex / decimal | Status | Interpretation |
|---:|---|---:|---|---|---|---|
| 1 | Sep. 15, 7:32:09 PM | 4625 | `msedge.exe` | `0x60bc` / 24764 | `006D` + `006A` | Wrong-password logon failure |
| 2 | Sep. 15, 8:34:02 PM | 4625 | `msedgewebview2.exe` | `0x561c` / 22044 | `006D` + `006A` | Wrong-password logon failure |
| 3 | Sep. 16, 9:16:53 PM | 4625 | `msedgewebview2.exe` | `0x5070` / 20592 | `006D` + `006A` | Wrong-password logon failure |
| 4 | Sep. 17, 11:23:28 AM | 4625 | `msedgewebview2.exe` | `0x2c4c` / 11340 | `006D` + `006A` | Fourth wrong-password failure |
| 5 | Sep. 17, 11:23:28 AM | 4740 | Windows security | — | — | `Master` locked out |
| 6 | Sep. 18, 2:57:33 PM | 4625 | `msedgewebview2.exe` | `0x4f34` / 20276 | `006E` | Valid identity/authentication data blocked by an account restriction |
| 7 | Sep. 18, 2:57:37 PM | 4625 | `msedge.exe` | `0x1c1c` / 7196 | `006E` | Valid identity/authentication data blocked by an account restriction |
| 8 | Sep. 18, 4:41:29 PM | 4625 | `msedge.exe` | `0x1c1c` / 7196 | `006D` + `006A` | Additional wrong-password failure after access was restored |
| 9 | Sep. 18, 6:21:36 PM | 4625 | `msedgewebview2.exe` | `0x31be` / 12734 | `006D` + `006A` | Additional WebView2 failure; no dialog observed |
| 10 | Sep. 18, 6:27:10 PM | 4625 | `msedgewebview2.exe` | `0x1d74` / 7540 | `006D` + `006A` | Live Grammarly-open warning displayed |
| 11 | Sep. 18, 6:27:37 PM | 4625 | `msedgewebview2.exe` | `0x132c` / 4908 | `006D` + `006A` | Second live warning, 27 seconds later |

The first and fourth wrong-password events are separated by 39 hours, 51
minutes, and 19 seconds, so all four occurred inside the 48-hour counter-reset
window. Event 4740 at the same second as failure 4 is the direct confirmation
that the threshold was reached.

## Screenshot evidence

### Event timeline

| Evidence | What it demonstrates |
|---|---|
| [01 — Edge failure](evidence/timeline/01-4625-2026-09-15-193209-edge.png) | First observed wrong-password failure and Edge caller PID. |
| [02 — WebView2 failure](evidence/timeline/02-4625-2026-09-15-203402-webview2.png) | Second wrong-password failure and WebView2 caller PID. |
| [03 — WebView2 failure](evidence/timeline/03-4625-2026-09-16-211653-webview2.png) | Third wrong-password failure and WebView2 caller PID. |
| [04 — Threshold failure](evidence/timeline/04-4625-2026-09-17-112328-webview2.png) | Fourth wrong-password failure at 11:23:28 AM. |
| [05 — Lockout](evidence/timeline/05-4740-2026-09-17-112328-lockout.png) | Event 4740 locks `Master` at that exact second. |
| [06 — WebView2 restriction](evidence/timeline/06-4625-2026-09-18-145733-webview2-restriction.png) | Later WebView2 request returned `0xC000006E`. |
| [07 — Edge restriction](evidence/timeline/07-4625-2026-09-18-145737-edge-restriction.png) | Edge returned the same account-restriction code four seconds later. |

### Process correlation

| Evidence | What it demonstrates |
|---|---|
| [Edge session-start process](evidence/process/01-edge-session-start-pid-7196.png) | PID 7196 (`0x1c1c`) was Edge, parented by Explorer and launched with `--no-startup-window --win-session-start`. |
| [Grammarly WebView2 process](evidence/process/02-grammarly-webview2-pid-20276.png) | PID 20276 (`0x4f34`) was WebView2 parented by `Grammarly.Desktop.exe`. |

### Live reproduction after monitor deployment

| Evidence | What it demonstrates |
|---|---|
| [First Grammarly-open warning](evidence/live-validation/01-grammarly-open-webview2-failure-182710.png) | Opening Grammarly was followed by a monitored WebView2 wrong-password failure at 6:27:10 PM. |
| [Second Grammarly-open warning](evidence/live-validation/02-grammarly-open-webview2-failure-182737.png) | A second monitored WebView2 wrong-password failure occurred 27 seconds later. |
| [Counter-zero verification](evidence/live-validation/03-bad-password-counter-zero.png) | After the administrative lockout-property write, `Win32_NetworkLoginProfile` reported `BadPasswordCount : 0` for `SteelByte\Master`. |
| [Final shutdown gate](evidence/live-validation/04-final-shutdown-gate-zero-counter.png) | Grammarly stopped, bad-password counter zero, and account not locked immediately before shutdown. |

See [Live Reproduction Record](evidence/live-validation/LIVE-REPRODUCTION-2026-09-18.md)
for the controlled observation, evidentiary limits, and containment status.

### Monitoring and recovery implementation

| Evidence | What it demonstrates |
|---|---|
| [Local-account state](evidence/implementation/01-local-account-status.png) | `Master` was enabled and no longer locked when checked. |
| [Popup test](evidence/implementation/02-popup-monitor-test.png) | The warning system displayed a harmless test notification. |
| [Task verification](evidence/implementation/03-scheduled-task-verification.png) | The enabled task watched Security Events 4625 and 4740 for `Master`. |
| [Unlock-helper validation](evidence/implementation/04-unlock-helper-validation.png) | The helper ran and correctly made no change while the account was unlocked. |
| [Safe write-path validation](evidence/implementation/05-lockout-write-path-validation.png) | The CIM lockout write was accepted while policy remained unchanged. |
| [Parallel-instance verification](evidence/implementation/06-task-parallel-policy-verification.png) | Task enabled; instance policy changed from `IgnoreNew` to `Parallel`; `PT5M` retained; backup XML created. |

## What is proved—and what is not

The evidence proves that background Edge/Edge WebView2 processes submitted the
four historical wrong-password attempts that accumulated inside the reset
window, and that the fourth attempt coincided with the lockout event.

The process tree also proves that the later September 18 WebView2 PID 20276 was
parented by Grammarly Desktop. It does **not** prove that the September 17 PID
11340—the process responsible for the threshold-triggering attempt—was also
parented by Grammarly, because that earlier process was no longer alive when
the parent tree was captured. Therefore:

- **Proved:** Edge and Edge WebView2 submitted the failures.
- **Proved:** Grammarly owned the later WebView2 PID 20276.
- **Proved:** Opening Grammarly during the controlled follow-up was immediately
  followed by two new monitored WebView2 wrong-password failures, 27 seconds
  apart.
- **Proved:** Event Viewer contains another WebView2 wrong-password event at
  6:21:36 PM that did not produce an observed dialog.
- **Strongly supported:** The active Grammarly workflow is the source of the
  newly reproduced failures when the new screenshots are considered together
  with the captured Grammarly-to-WebView2 parent process tree.
- **Strongly supported:** The missing dialog was caused by the original
  notification task's `IgnoreNew`/five-minute behavior or by a hidden instance;
  Task Scheduler history was not enabled, so the exact action history is not
  recoverable.
- **Not proved:** Grammarly specifically generated the September 17 fourth
  failure.
- **Not proved:** which internal Edge, Web Account Manager, or Grammarly cache
  supplied the stale password.

The two reproduced failures were treated as two attempts toward the
four-attempt threshold. After Grammarly was closed and the administrative
`Lockout = $false` write was repeated, `Win32_NetworkLoginProfile` reported
`BadPasswordCount : 0` for `SteelByte\Master`. The earlier policy verification
still showed a threshold of four and a 2,880-minute duration and observation
window. Because the first attempted counter query used an unavailable `net
user` output field, there is no valid pre-write numerical counter capture; the
evidence proves the final zero state, not a directly measured `2`-to-`0`
transition.

## Status-code interpretation

- `0xC000006D` — `STATUS_LOGON_FAILURE`: invalid username or authentication
  information.
- `0xC000006A` — `STATUS_WRONG_PASSWORD`.
- `0xC000006E` — `STATUS_ACCOUNT_RESTRICTION`: the username and authentication
  information were valid, but an account restriction prevented authentication.

The September 18 `006E` events are therefore not described as additional
wrong-password attempts. They are retained because they show continued
background authentication activity while an account restriction existed.

## Recovery performed before the investigation

Access was regained through an offline recovery on this personally owned workstation. The BitLocker recovery key only made the encrypted volume accessible; it did not authenticate or unlock the account. The recovery method bypasses the normal sign-in boundary, so its details are intentionally left out of this public record. System files changed during recovery were restored and the intended password was set again afterward.

## Corrective controls

1. Investigated the background Edge and Grammarly/WebView2 processes associated
   with the observed authentication activity.
2. Preserved the four-attempt threshold and 48-hour lockout/reset window.
3. Created `Notify-MasterLogon.ps1` and an event-triggered scheduled task named
   **Master Account Lockout Warning**.
4. Configured the task to watch the Security log for Events 4625 and 4740
   involving `Master`.
5. Created `Unlock-Master.ps1` as a recovery helper using the supported local
   account lockout property.
6. Kept the system execution policy unchanged; only the individual helper/task
   PowerShell processes use `-ExecutionPolicy Bypass`.
7. Backed up the scheduled-task XML and changed its multiple-instance policy
   from `IgnoreNew` to `Parallel` so concurrent failures are not silently
   discarded while a modal warning remains open.

## Validation strategy

No invalid password was deliberately submitted. Testing instead used:

- parser validation of the final PowerShell scripts;
- a harmless Application-log event to exercise the popup path;
- rereading the scheduled task after registration; and
- invoking the account lockout write while `Lockout` was already `False`.

The helper correctly reported **No change—the account was not locked.** A real
`True`-to-`False` test was intentionally avoided because there was no safe
alternate interactive account.

## AI validation lessons

Several proposed administrative steps required correction:

- `Unlock-LocalUser` was suggested but does not exist in the installed module.
- One diagnostic expression contained a PowerShell parser error.
- Direct script invocation was blocked by the existing execution policy.
- Replacing a script-level `exit` with `return` and using a process-scoped
  execution-policy bypass resolved the issues without weakening system policy.

Those failures and corrections are preserved in `evidence/appendix/`. They
demonstrate why a technician must verify AI assistance against the live system.

## Repository contents

```text
.
├── README.md
├── RUNBOOK.md
├── EVIDENCE-MANIFEST.tsv
├── notes/
│   └── Windows-Account-Lockout-Investigation-Handoff-2026-09-23.txt
├── evidence/
│   └── live-validation/
│       └── LIVE-REPRODUCTION-2026-09-18.md
└── screenshots/
```

RUNBOOK.md is Revision 2.0 (September 23, 2026), which adds the laptop evidence, the controlled Grammarly comparison, Process Creation auditing, and the correction that clearing the lockout flag does not reset a bad-password count. Screenshots are added after redaction. Private evidence, the chat transcript, and the detailed recovery record are kept out of this repository.

## Microsoft references

- [Event 4625 — An account failed to log on](https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-4625)
- [Event 4740 — A user account was locked out](https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-4740)
- [NTSTATUS values](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-erref/596a1078-e883-4972-9bbc-49e60bebca55)
- [Win32_UserAccount class](https://learn.microsoft.com/en-us/windows/win32/cimwin32prov/win32-useraccount)
- [USER_INFO_1008 and UF_LOCKOUT](https://learn.microsoft.com/en-us/windows/win32/api/lmaccess/ns-lmaccess-user_info_1008)
- [NetUserSetInfo](https://learn.microsoft.com/en-us/windows/win32/api/lmaccess/nf-lmaccess-netusersetinfo)
- [Win32_NetworkLoginProfile class](https://learn.microsoft.com/en-us/windows/win32/cimwin32prov/win32-networkloginprofile)
- [Task Scheduler MultipleInstancesPolicy](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskschedulerschema-multipleinstancespolicy-settingstype-element)
- [Task Scheduler ExecutionTimeLimit](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskschedulerschema-executiontimelimit-settingstype-element)
- [Reset account lockout counter after](https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/security-policy-settings/reset-account-lockout-counter-after)
- [USER_INFO_3 and read-only bad-password count](https://learn.microsoft.com/en-us/windows/win32/api/lmaccess/ns-lmaccess-user_info_3)

## Publication status

Public version. Full SIDs, credential identifiers, account GUIDs, and sign-in bypass steps are excluded.
