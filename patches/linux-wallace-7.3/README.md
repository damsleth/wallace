# Wallace Linux 7.3 carries

These patches apply in order with `git am` to Aurora commit [`ce759008`](https://github.com/aurora-silicon/linux). The daily kernel additionally merges mainline `v7.3.3`.

| Patch | Subject | Author |
|---|---|---|
| 0001 | Skip locked EL2 guest-timer and vGIC writes | CJ Damsleth |
| 0002 | Stop inherited non-adoptable ANS before booting | CJ Damsleth |
| 0003 | Allow WAKEUP as the only bare SPMI command | CJ Damsleth |
| 0004 | Keep cpu@10105 as a disabled placeholder | CJ Damsleth |
| 0005 | Report ANS crashes on NVMe root | CJ Damsleth |
| 0006 | Bind sn201202x only on request | CJ Damsleth |
| 0007 | Admit the 26.5.2 GPU firmware | CJ Damsleth |
| 0008 | Match macOS fast-die caps | CJ Damsleth |
| 0009 | Expose read-only fast-die limiter state | CJ Damsleth |
| 0010 | Keep sleep-retained PMP entries on | CJ Damsleth |
| 0011 | Refuse conflicting PMP sleep policies | CJ Damsleth |
