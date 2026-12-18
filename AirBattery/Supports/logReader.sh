IFS=$'\n'
if [ "x$1" = "xmac" ]; then
    PRED='subsystem == "com.apple.bluetooth" AND (category == "CBStackDeviceMonitor" OR category == "Server.GATT" OR category == "CBPowerSource") AND (eventMessage CONTAINS "Battery" OR eventMessage CONTAINS "Power source updated" OR eventMessage CONTAINS "statedump: 0x001A" OR eventMessage CONTAINS "statedump: 0x001D")'
    STYLE="--style"
    FORMAT="compact"

    # Prefer START_TS (absolute time) if provided; otherwise fall back to a short --last window ($2)
    if [ -n "$START_TS" ]; then
        data=$(/usr/bin/nice -n 19 /usr/bin/log show $STYLE $FORMAT --info --predicate "$PRED" --start "$START_TS" 2>/dev/null)
    else
        WINDOW="${2:-10m}"
        data=$(/usr/bin/nice -n 19 /usr/bin/log show $STYLE $FORMAT --info --predicate "$PRED" --last "$WINDOW" 2>/dev/null)
    fi

    btData=$(/usr/sbin/system_profiler SPBluetoothDataType 2>/dev/null)

    lookup_mac() {
        echo "$btData" | awk -v n="$1" '
            /^ +[^ ].*:$/ { cur=$0; sub(/^ +/,"",cur); sub(/:$/,"",cur) }
            /^ +Address:/ && cur==n { print $2; exit }'
    }

    lookup_type() {
        echo "$btData" | awk -v n="$1" '
            /^ +[^ ].*:$/ { cur=$0; sub(/^ +/,"",cur); sub(/:$/,"",cur) }
            /^ +Minor Type:/ && cur==n { sub(/^ +Minor Type: */,""); print; exit }'
    }

    # macOS 26+: bluetoothd exposes battery for BLE peripherals via CBPowerSource logs
    for i in `echo "$data"|grep "CBPowerSource"|grep "Power source updated"|grep "Battery"`
    do
        time=`echo $i|awk '{print $1"T"$2}'`
        name=`echo $i|grep -o "Nm '[^']*'"|head -1|sed "s/Nm '//;s/'\$//"`
        if [ "x$name" = "x" ]; then continue; fi
        acCa=`echo $i|grep -o "AcCa [A-Za-z]*"|head -1|sed "s/AcCa //"`
        minor=`lookup_type "$name"`
        type="${minor:-$acCa}"
        batt=`echo $i|grep -o "Battery [+-]*[0-9]*%"|grep -oE "[0-9]+"|head -1`
        stat=`echo $i|grep -o "Battery [+-]*[0-9]*%"|grep -oE "[+-]"|head -1`
        if [ "x$batt" = "x" ]; then continue; fi
        mac=`lookup_mac "$name"`
        vid=`echo $i|grep -o "VID 0x[0-9A-Fa-f]*"|head -1|sed "s/VID //"`
        pid=`echo $i|grep -o "PID 0x[0-9A-Fa-f]*"|head -1|sed "s/PID //"`
        echo "{\"time\": \"$time\", \"vid\": \"$vid\", \"pid\": \"$pid\", \"type\": \"$type\", \"mac\": \"$mac\", \"name\": \"$name\", \"level\": $batt, \"status\": \"$stat\"}"
    done

    for i in `echo "$data"|grep "CBStackDeviceMonitor"|grep "Battery"|grep -v "VID 0x004C"`
    do
        time=`echo $i|awk '{print $1"T"$2}'`
        name=`echo $i|grep -o ", Nm '[^']*'"|sed "s/, Nm '//g;s/'\$//g"`
        type=`echo $i|grep -o ", DvT [A-z]*"|sed "s/, DvT //g"`
        batt=`echo $i|grep -o ", Battery M [+-]*[0-9]*%"|grep -oE "[0-9]+"`
        stat=`echo $i|grep -o ", Battery M [+-]*[0-9]*%"|grep -Eo "\+|\-"`
        mac=`echo $i|grep -o ", BDA [A-z0-9:]*"|sed "s/, BDA //g"`
        vid=`echo $i|grep -o ", VID 0x[A-z0-9]*"|sed "s/, VID //g"`
        pid=`echo $i|grep -o ", PID 0x[A-z0-9]*"|sed "s/, PID //g"`
        if [ "x$batt" != "x" ] && [ "x$name" != "x" ] && [ "x$mac" != "x" ]; then
            echo "{\"time\": \"$time\", \"vid\": \"$vid\", \"pid\": \"$pid\", \"type\": \"$type\", \"mac\": \"$mac\", \"name\": \"$name\", \"level\": $batt, \"status\": \"$stat\"}"
        fi
    done
    devData=`echo "$data"|grep -E "statedump: 0x001A Characteristic Value|statedump: 0x001D Characteristic Value"|grep -o "\[[A-z0-9 ]*\]"|sed 's/\[ //g;s/ \]//g'|awk '{if (NR%2==1) {line=$0} else {print line, $0}}'|awk 'length($0) == 23'`
    times=`echo "$data"|grep -E "statedump: 0x001D Characteristic Value"|awk '{print $1"T"$2}'`
    if [ `echo "$devData"|wc -l` = `echo "$times"|wc -l` ];then
        for i in `paste -d ' ' <(echo "$times") <(echo "$devData")`
        do
            if [ `echo $i|wc -w|tr -d " "` = "9" ];then
                time=`echo $i|awk '{print $1}'`
                batt=`echo $i|awk '{print "0x"$NF}'`
                vid=`echo $i|awk '{print "0x"$4$3}'`
                pid=`echo $i|awk '{print "0x"$6$5}'`
                name=`echo "$btData"|grep -B3 $pid|sed -n '1p'|sed 's/^ *//g;s/:$//g'`
                type=`echo "$btData"|grep -A5 $pid|grep "Minor Type: "|sed 's/^ *Minor Type: //g'`
                mac=`echo "$btData"|grep -B2 $pid|sed -n '1p'|sed 's/^ *Address: //g;s/:$//g'`
                if [ "x$name" != "x" ] && [ "x$mac" != "x" ]; then
                    echo "{\"time\": \"$time\", \"vid\": \"$vid\", \"pid\": \"$pid\", \"type\": \"$type\", \"mac\": \"$mac\", \"name\": \"$name\", \"level\": $(($batt)), \"status\": \"?\"}"
                fi
            fi
        done
    fi
else
    syslog=$1
    type=$2
    id=$3

    data=`$syslog $type -u $id --process SpringBoard -m '"Accessory Category" = Pencil;' -T SpringBoard`
    batt=`echo "$data"|grep "Current Capacity"|grep -o "[0-9]*"|sed -n '$p'`
    stat=`echo "$data"|grep "Is Charging"|grep -o "[0-9]*"|sed -n '$p'`
    model=`echo "$data"|grep "Product ID"|grep -o "[0-9]*"|sed -n '$p'`
    vendor=`echo "$data"|grep "Vendor ID"|grep -v Source|grep -o "[0-9]*"|sed -n '$p'`
    if [ x"$vendor" = "x76" ]; then vendor="Apple"; else vendor="Other"; fi

    #data=`$syslog $type -u $id -m 'name = Pencil' --process SpringBoard -T SpringBoard|tr ';' '\n'`
    #batt=`echo "$data"|grep "percentCharge ="|grep -o "[0-9]*"|sed -n '$p'`
    #stat=`echo "$data"|grep "charging ="|tr -d " "|sed 's/charging=//g'|sed -n '$p'`
    #model=`echo "$data"|grep "productIdentifier ="|grep -o "[0-9]*"|sed -n '$p'`
    #vendor=`echo "$data"|grep "vendor ="|tr -d " "|sed 's/vendor=//g'|sed -n '$p'`
    #if [ x"$stat" = "xYES" ]; then stat=1; else stat=0; fi
    echo "{\"level\": $batt, \"status\": $stat, \"model\": \"$model\", \"vendor\": \"$vendor\"}"
fi
