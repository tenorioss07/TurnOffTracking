# service.sh
MODDIR="${0%/*}"

STATE_FILE="/data/local/tmp/sensor_privacy_state"

ACTION=$1
if [ "$ACTION" = "enable" ]; then
  CMD_STATE="enabled"
  SVC_STATE="enable"
  BIN_STATE="1"
  LOC_STATE="true"
else
  CMD_STATE="disabled"
  SVC_STATE="disable"
  BIN_STATE="0"
  LOC_STATE="false"
fi

# Gera a notificação do estado atual
notify() {
    _TITLE="$1"
    _MSG="$2"
    su -lp 2000 -c "cmd notification post -S bigtext -t '$_TITLE' 'sensor_privacy' '$_MSG'"
}

# Obtem a versão do android para executar o módulo e alterar as permissões
get_service_code() {
    case "$(getprop ro.build.version.release)" in
        13|14|15|16|17) echo 9 ;;
        12)          echo 8 ;;
        10|11)       echo 4 ;;
        *)           echo "" ;;
    esac
}

# Verifica o estado da tela para detectar se está desativada ou não
get_screen_state() {
    _PWR=$(dumpsys power 2>/dev/null)
    if echo "$_PWR" | grep -qE "mWakefulness=Awake|mWakefulnessRaw=Awake"; then
        if dumpsys window 2>/dev/null | grep -qE "mShowingDream=true|mDreamingLockscreen=true"; then
            echo "OFF"
            return
        fi
        echo "ON"
        return
    fi
    for BL in /sys/class/leds/lcd-backlight/brightness /sys/class/backlight/panel0-backlight/brightness; do
        if [ -f "$BL" ]; then
            _BRI=$(cat "$BL" 2>/dev/null)
            [ "${_BRI:-0}" -gt 0 ] && echo "ON" && return
        fi
    done
    echo "OFF"
}

# Função que altera o estado da localização ao bloquear/desbloquear a tela
set_location() {
    # usa LOC_STATE (true/false) e BIN_STATE
    settings put secure location_mode "$BIN_STATE" 2>/dev/null
    cmd location set-location-enabled "$LOC_STATE" 2>/dev/null
}

# Função que altera o estado do bluetooth ao bloquear/desbloquear a tela
set_bluetooth() {
    # usa SVC_STATE e CMD_STATE
    cmd bluetooth_manager "$SVC_STATE" 2>/dev/null
    svc bluetooth "$SVC_STATE" 2>/dev/null
    settings put global bluetooth_on "$BIN_STATE" 2>/dev/null
}

# Função que altera o estado do NFC ao bloquear/desbloquear a tela
set_nfc() {
    # $1 = enable / disable
    if [ "$1" = "disable" ]; then
        SVC_STATE="disable"
    else
        SVC_STATE="enable"
    fi

    svc nfc $SVC_STATE 2>/dev/null
    cmd nfc set-nfc-enabled $1 2>/dev/null
}

# Função que altera o estado do wifi ao bloquear/desbloquear a tela
set_wifi() {
    # a mesma lógica pro WiFi que você queria
    cmd wifi set-wifi-enabled "$CMD_STATE" 2>/dev/null
    svc wifi "$SVC_STATE" 2>/dev/null
    settings put global wifi_on "$BIN_STATE" 2>/dev/null
}

toggle_sensor_privacy() {
    MAX_ATTEMPTS=100
    ATTEMPT=0

    while [ $ATTEMPT -lt $MAX_ATTEMPTS ]; do
        if service list | grep -q "sensor_privacy"; then
            break
        fi
        sleep 1
        ATTEMPT=$((ATTEMPT + 1))
    done

    if [ $ATTEMPT -eq $MAX_ATTEMPTS ]; then
        notify "Sensor Privacy" "Erro: sensor_privacy não disponível"
        return 1
    fi

    SERVICE_CODE=$(get_service_code)
    [ -z "$SERVICE_CODE" ] && notify "Sensor Privacy" "Erro: versão não reconhecida" && return 1

    if [ -f "$STATE_FILE" ]; then
        service call sensor_privacy $SERVICE_CODE i32 0
        rm -f "$STATE_FILE"
        notify "Sensor Privacy" "Microfone e câmera LIBERADOS"
    else
        service call sensor_privacy $SERVICE_CODE i32 1
        echo "1" > "$STATE_FILE"
        notify "Sensor Privacy" "Microfone e câmera BLOQUEADOS"
    fi
}

# Função que bloqueia os sensores, camera e microfone ao bloquear a tela
lock_sensors() {
    SERVICE_CODE=$(get_service_code)
    [ -z "$SERVICE_CODE" ] && return 1

    if [ ! -f "$STATE_FILE" ]; then
        service call sensor_privacy $SERVICE_CODE i32 1
        echo "1" > "$STATE_FILE"
        # aqui já tá determinado como disable
        ACTION=disable
        CMD_STATE="disabled"; SVC_STATE="disable"; BIN_STATE="0"; LOC_STATE="false"
        set_location
        set_bluetooth
        set_wifi
        set_nfc
        notify "Sensor Privacy" "Tela desligada — BLOQUEADOS"
    fi
}

# Função que desbloqueia os sensores ao desbloquear a tela
unlock_sensors() {
    SERVICE_CODE=$(get_service_code)
    [ -z "$SERVICE_CODE" ] && return 1

    if [ -f "$STATE_FILE" ]; then
        service call sensor_privacy $SERVICE_CODE i32 0
        rm -f "$STATE_FILE"
        ACTION=enable
        CMD_STATE="enabled"; SVC_STATE="enable"; BIN_STATE="1"; LOC_STATE="true"
        set_wifi
        notify "Sensor Privacy" "Tela ligada — LIBERADOS"
    fi
}

# Função que reinicia o dispositivo automaticamente sempre que bater as 00:00
auto_reboot_at_midnight() {
    LAST_REBOOT_DAY=""

    while true; do
        CUR_HOUR=$(date +%H:%M)
        CUR_DAY=$(date +%d)

        if [ "$CUR_HOUR" = "00:00" ] && [ "$LAST_REBOOT_DAY" != "$CUR_DAY" ]; then
            LAST_REBOOT_DAY="$CUR_DAY"
            notify "Auto Reboot" "Reiniciando à meia-noite..."
            sleep 15
            setprop sys.powerctl reboot 2>/dev/null
            svc power reboot 2>/dev/null
            reboot 2>/dev/null
            break
        fi
        sleep 30
    done
}

# Bloqueia no boot se a tela já estiver desligada
if [ "$(get_screen_state)" = "OFF" ]; then
    lock_sensors
fi

auto_reboot_at_midnight &

PREV_STATE=$(get_screen_state)

while true; do
    CURR_STATE=$(get_screen_state)

    if [ "$CURR_STATE" = "ON" ] && [ "$PREV_STATE" = "OFF" ]; then
        unlock_sensors
        POLL_INTERVAL=2
    elif [ "$CURR_STATE" = "OFF" ] && [ "$PREV_STATE" = "ON" ]; then
        lock_sensors
        POLL_INTERVAL=2
    fi

    PREV_STATE="$CURR_STATE"
    sleep "${POLL_INTERVAL:-2}"
done
