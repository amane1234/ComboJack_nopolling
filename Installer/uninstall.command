#!/bin/bash

if [[ $EUID -ne 0 ]];
then
    exec sudo /bin/bash "$0" "$@"
fi

# uninstall
launchctl bootout system/com.ComboJack 2>/dev/null
rm -f /Library/LaunchDaemons/com.ComboJack.plist /usr/local/bin/ComboJack
rm -rf /usr/local/share/ComboJack
echo
echo "ComboJack is removed."
echo
exit 0
