WALLACE M4 - enroll in 1TR
==========================

These are staged enrollment options, not a scheduled 1TR step. Keep the
rollback proxy enrolled until CJ chooses otherwise. Check docs/NEXT_STEPS.md
and the current allowlist before enrollment; CJ performs all 1TR steps.

If /Volumes/linux is not mounted:
  diskutil mount disk0s3

Always check the size before kmutil (shasum is not in 1TR; hashes were checked on the Mac):
  ls -l <file>

Wallace 7.3.0-w2 (67a6fea7): w1 + GPU kept on through sleep (99af69b5..., 33882112 bytes).
Suspend test 5076 PASS 2026-11-08 (8/8). Lid close still does NOT suspend (sleep stays off in the root).
  kmutil configure-boot -c /Volumes/linux/wallace-7.3.0-w2-67a6fea7/wallace-7.3.0-w2-67a6fea7.build1.bin --raw --entry-point 2048 --lowest-virtual-address 0 -v /Volumes/m1n1

Wallace 7.3.0-w1 (e9accf0e): Aurora-derived daily, GPU + headphone jack (790aa23f..., 33882112 bytes).
Rig window 2015 PASS 2026-11-08. The BUILDHOST Image twin matched.
NOTE: on w1 closing the lid does NOT suspend; the machine keeps running. Shut down before bagging it.
  kmutil configure-boot -c /Volumes/linux/wallace-7.3.0-w1-e9accf0e/wallace-7.3.0-w1-e9accf0e.build1.bin --raw --entry-point 2048 --lowest-virtual-address 0 -v /Volumes/m1n1

Rollback: the m1n1 proxy (1394c345..., 1097728 bytes). It boots to the DebugUSB proxy, not to Linux;
chainload from the Mac or re-enroll w2/w1 afterwards.
  kmutil configure-boot -c /Volumes/linux/rollback-m1n1-1394c345.bin --raw --entry-point 2048 --lowest-virtual-address 0 -v /Volumes/m1n1

Only pass a .build1.bin or the rollback-m1n1 .bin to kmutil, never a disk image (wallace-root*.img, wallace-home.img).
Never let 1TR repair or write this partition.
