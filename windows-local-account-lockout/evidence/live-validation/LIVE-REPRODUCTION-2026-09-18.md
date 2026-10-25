# Live Reproduction Record — September 18, 2026

## Purpose

This record documents real post-implementation data from the warning system.
It is not the earlier harmless popup test.

## Observed sequence

1. Event Viewer recorded a WebView2 wrong-password failure at 6:21:36 PM.
2. No dialog was observed for that event.
3. The owner opened or interacted with Grammarly Desktop while already signed
   in to Windows.
4. The monitoring task displayed a failed-password warning at 6:27:10 PM.
5. A second warning appeared at 6:27:37 PM, 27 seconds later.
6. The three Security events identified this calling executable:

   `C:\Program Files (x86)\Microsoft\EdgeWebView\Application\[version]\msedgewebview2.exe`

7. All three events reported:

   - Status `0xC000006D` — logon failure.
   - Substatus `0xC000006A` — wrong password.

## Evidence value

The two visible warnings are genuine Security-log-triggered notifications and
demonstrate that the monitoring system detects live failures. The additional
6:21:36 PM Security record demonstrates that the warning count was incomplete:
three WebView2 failures occurred, but only two dialogs were observed.

Considered together with the earlier process-tree capture showing
`Grammarly.Desktop.exe` as the parent of a live `msedgewebview2.exe` process,
this is strong evidence that the active Grammarly workflow is reproducing the
bad-password behavior.

## Unique event identifiers

| Time | Record ID | PID hex / decimal | Dialog observed |
|---|---:|---:|---|
| 6:21:36 PM | `484316` | `0x31be` / 12734 | No |
| 6:27:10 PM | `484541` | `0x1d74` / 7540 | Yes |
| 6:27:37 PM | `484585` | `0x132c` / 4908 | Yes |

Different timestamps, record IDs, and PIDs prove these are three distinct
events rather than repeated views of one event.

## Missed-dialog analysis

The task configuration later showed:

- `MultipleInstancesPolicy : IgnoreNew`
- `ExecutionTimeLimit : PT5M`

With `IgnoreNew`, Task Scheduler does not start a new instance when an earlier
instance remains running. A modal warning keeps the PowerShell process alive
until the user closes the dialog or the execution limit terminates it. A task
starting at 6:21:36 PM would reach its five-minute limit at approximately
6:26:36 PM, 34 seconds before the first visible 6:27:10 PM warning. This timing
strongly supports a hidden, suppressed, or time-limited task instance.

The Task Scheduler Operational log did not contain historical entries for the
relevant interval, so the exact task-action sequence cannot be proved. The task
was backed up and changed to `Parallel`, allowing every future event to start
its own dialog even if another warning is still open. Verification returned:

- task enabled: `True`;
- multiple-instance policy: `Parallel`;
- execution-time limit: `PT5M`; and
- backup created: `True`.

## Evidentiary limits

The notification screenshots contain the executable path, time, and status
codes, but they do not show the caller PIDs or parent PIDs for those exact
events. The later Event Viewer XML captures establish the three PIDs, but they
do not independently establish each process's parent. The evidence also does
not reveal which internal credential store or token path supplied the
incorrect Windows password.

## Safety and containment status

Because the workstation policy locks `Master` after four invalid attempts, the
three reproduced WebView2 failures were treated as active attempts while
Grammarly was closed. A separate 4:41:29 PM Edge failure also exists, but
counter-clearing actions occurred during the investigation; the four evening
records are not claimed as one uninterrupted four-attempt accumulation.

An elevated administrative write set the local account's documented `Lockout`
property to `False`. A subsequent read from `Win32_NetworkLoginProfile`
reported:

- Name: `SteelByte\Master`
- `BadPasswordCount : 0`
- LastLogon: September 18, 2026, 2:56:16 PM

This verifies the final zero-count state without consuming another password
attempt. The earlier policy output remained:

- Lockout threshold: 4
- Lockout duration: 2,880 minutes
- Lockout observation window: 2,880 minutes

The first attempted before/after counter check incorrectly expected `net user
Master` to expose a `Bad password count` line. It did not on this Windows build,
so the assignments failed and retained unrelated old variable values. The
correct verification source was `Win32_NetworkLoginProfile`.

Because there is no valid numerical counter capture immediately before the
administrative write, this record proves that the final count was zero but does
not claim a directly measured nonzero-to-zero transition. No policy value was
changed.

A final pre-shutdown check confirmed:

- `GrammarlyRunning : False`
- `BadPasswordCount : 0`
- `AccountLocked : False`

Grammarly should remain closed until its stale authentication state is
remediated.
