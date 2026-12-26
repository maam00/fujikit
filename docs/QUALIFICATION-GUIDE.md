# Help verify USB recipe support for your Fujifilm camera

Use a Mac and a USB data cable. This guide tests one exact camera model and firmware version. It never unlocks writing. Maintainers review hardware records before enabling support.

## Try the process offline

```sh
fuji qualify-guide --rehearse
```

This uses a simulated camera. The files in `backups/rehearsal/` cannot verify hardware. Do not submit them.

## Check your camera

Charge the battery, connect the camera and select **NETWORK/USB SETTING → CONNECTION MODE → USB RAW CONV./BACKUP RESTORE**. Run this read-only check.

```sh
fuji qualify-guide
```

If you see `verified`, regular USB slot writes are already supported. If your firmware is `read_only`, you can volunteer to test it. If the guide refuses the camera, stop here and see [compatibility](COMPATIBILITY.md).

## Run the supervised test

**The test temporarily replaces the last custom slot, typically C7.** Use a slot you can spare. An interruption can leave the test settings on your camera. On some cameras a factory-fresh slot inherits the live image quality the first time it is saved. See the [compatibility notes](COMPATIBILITY.md) before testing an unused slot.

```sh
fuji qualify-guide --qualify-unverified-firmware
```

1. Check the model and firmware. Type `TEST` only if you consent to both the full test and the restart check. The guide saves every slot to a private backup, tests values on the last slot, restores it and checks every slot. It then puts the test look back for the power cycle.
2. **Wait for the restart prompt.** Switch the camera off and on. Reconnect in the same USB mode. Leave all slots unchanged.
3. Type `RESTARTED` after the power cycle. This is your confirmation that you actually restarted the camera. The guide verifies that the test look persisted, restores your original slot and compares every slot again.

To pause at step 2, press Return. The test look stays on the camera. Keep the session folder and use the exact resume command printed by the guide before using the camera again. The command has this form.

```sh
fuji qualify-guide --resume 'backups/guide-SESSION-ID' --qualify-unverified-firmware
```

Use the same camera, firmware and unmodified backup. A session can be resumed only at the power-cycle checkpoint. Use `--backups` on a new test to choose a private local parent folder outside any shared or tracked directory.

## Review the result

After a successful restore, inspect **only `record.json`** for private information and coverage gaps. The four required checks are write, readback, restore and restart persistence. The record also lists individual settings that failed or were skipped. You can attach the reviewed record to an [Add Camera issue](https://github.com/maam00/fujikit/issues/new?template=add_camera.yml). Nothing is uploaded automatically.

Keep the session folder, logs, pending and failed records private. **Never post `backup.json`**. It contains your serial number and slot contents.

If the test look or another slot changed during the pause, the guide stops without restoring anything. Review your edits before deciding whether to recover the original. The last slot may still contain the test look.

If a test stops unexpectedly, keep the backup and inspect the slots before using the camera. Do not repeat a restore that may already have started. The `finish.started` marker prevents an accidental replay. If the original last slot needs recovery, check the camera identity, backup path and actual slot number. For example, if the test used C7 and you have confirmed you want to overwrite C7 with the saved original, replace the example path below with your own. A manual recovery cannot produce a passing record.

```sh
fuji restore 'backups/guide-SESSION-ID/backup.json' --slot 7 --qualify-unverified-firmware
```
