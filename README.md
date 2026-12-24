# ComboJack

![screen](./Installer/Screenshot.png)

This fork watches the jack through CoreAudio events instead of polling the codec every 250 ms.

Hackintosh combojack support for alc236 layout 68/alc256 layout 56/alc289 layout 68/alc295 layout 33.

-  Use bootargs `alcverbs=1` or DeviceProperties to audio pci-root `alc-verbs | DATA | 01000000`
-  To install, unzip the release and run install.command
-  To uninstall, run uninstall.command from the same zip
-  When you attach a headphone there will be a popup asking about headphone type.
-  Refactor
-  Fix on sleep wake
-  Bug fix

## Building

### From GitHub:

Install Xcode, clone the GitHub repo and enter the top-level directory.  Then:

```sh
xcodebuild -configuration Release
```

## Logs

```sh
log show --last 1h --predicate 'process == "ComboJack"'
```

## Testing

`Tests/run.sh` checks the verbs sent for each codec and the plug, unplug and wake behaviour against a fake codec.

Credits
-----

- [hackintosh-stuff](https://github.com/hackintosh-stuff) for creating [ComboJack](https://github.com/hackintosh-stuff/ComboJack)
- [vit9696](https://github.com/vit9696) for [AppleALC](https://github.com/acidanthera/AppleALC)
- [mbarbierato](https://github.com/mbarbierato) for developing
- [Lorys89](https://github.com/Lorys89) for setting alc verbs and add codec support
- [Linux code Source](https://github.com/torvalds/linux/blob/master/sound/pci/hda/patch_realtek.c)
