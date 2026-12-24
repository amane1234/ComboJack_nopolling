#!/bin/bash

if [[ $EUID -ne 0 ]];
then
    exec sudo /bin/bash "$0" "$@"
fi

cd "$( dirname "${BASH_SOURCE[0]}" )"

# Clean legacy stuff
#
sudo launchctl bootout system/com.ComboJack 2>/dev/null && sleep 2 # let the old one exit
sudo rm -rf /Library/Extensions/CodecCommander.kext
sudo rm -f /usr/local/bin/ALCPlugFix
sudo rm -f /Library/LaunchAgents/good.win.ALCPlugFix
sudo rm -f /Library/LaunchDaemons/good.win.ALCPlugFix
sudo rm -f /usr/local/bin/hda-verb
sudo rm -f /usr/local/share/ComboJack/Headphone.icns
sudo rm -f /usr/local/share/ComboJack/l10n.json

# install ComboJack; stop at the first failure
set -e
mkdir -p /usr/local/bin /usr/local/share/ComboJack
install -m 755 -o root -g wheel ComboJack /usr/local/bin/ComboJack
xattr -d com.apple.quarantine /usr/local/bin/ComboJack 2>/dev/null || true
install -m 644 -o root -g wheel Headphone.icns /usr/local/share/ComboJack/Headphone.icns
install -m 644 -o root -g wheel com.ComboJack.plist /Library/LaunchDaemons/com.ComboJack.plist
launchctl bootstrap system /Library/LaunchDaemons/com.ComboJack.plist
echo
echo "ComboJack is running. Also, it may be a good idea to turn off \"Use"
echo "ambient noise reduction\" when using an input method other than"
echo "the internal mic (meaning line-in, headset mic). As always: YMMV."
echo
echo "Enjoy!"
echo
exit 0
