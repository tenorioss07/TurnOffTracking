#!/system/bin/sh
MODDIR="${0%/*}"

STATE_FILE="/data/local/tmp/sensor_privacy_state"
SCREEN_LOCK_FILE="/data/local/tmp/sensor_privacy_screen_locked"
AUTO_SENSOR_FILE="/data/local/tmp/sensor_privacy_auto"

BT_JOB_PID=""
WIFI_JOB_PID=""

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

is_device_idle_locked() {
    [ "$(get_screen_state)" = "OFF" ] &&
    [ -f "$SCREEN_LOCK_FILE" ]
}

# Função que altera o estado da localização ao bloquear/desbloquear a tela
set_location() {
    # usa LOC_STATE (true/false) e BIN_STATE
    settings put secure location_mode "$BIN_STATE" 2>/dev/null
    cmd location set-location-enabled "$LOC_STATE" 2>/dev/null
}

# Função que altera o estado do bluetooth ao bloquear/desbloquear a tela
set_bluetooth() {
    _BT_TARGET="$SVC_STATE"

    if [ "$_BT_TARGET" = "disable" ]; then
        sleep 3600
        is_device_idle_locked || return 0
    fi

    cmd bluetooth_manager "$_BT_TARGET" 2>/dev/null ||
        svc bluetooth "$_BT_TARGET" 2>/dev/null
}

# Função que altera o estado do NFC ao bloquear/desbloquear a tela
set_nfc() {
    case "$1" in
        disable)
            svc nfc disable 2>/dev/null ||
                cmd nfc disable-nfc 2>/dev/null
            ;;
        enable)
            svc nfc enable 2>/dev/null ||
                cmd nfc enable-nfc 2>/dev/null
            ;;
    esac
}

# Função que altera o estado do wifi ao bloquear/desbloquear a tela
set_wifi() {
    _WIFI_CMD="$CMD_STATE"
    _WIFI_SVC="$SVC_STATE"

    if [ "$_WIFI_SVC" = "disable" ]; then
        sleep 60
        is_device_idle_locked || return 0
    fi

    cmd wifi set-wifi-enabled "$_WIFI_CMD" 2>/dev/null ||
        svc wifi "$_WIFI_SVC" 2>/dev/null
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

# Executa a ação solicitada, se houver
if [ "$ACTION" = "toggle" ]; then
    toggle_sensor_privacy
    exit 0
fi

# Função que bloqueia os sensores, camera e microfone ao bloquear a tela
lock_sensors() {
    # Evita executar duas vezes na mesma sessão de bloqueio
    [ -f "$SCREEN_LOCK_FILE" ] && return 0

    SERVICE_CODE=$(get_service_code)

    # Registra o bloqueio da tela
    touch "$SCREEN_LOCK_FILE"

    # Bloqueia os sensores somente se ainda não estiverem bloqueados
    if [ ! -f "$STATE_FILE" ]; then
        if [ -n "$SERVICE_CODE" ]; then
            service call sensor_privacy "$SERVICE_CODE" i32 1
            echo "1" > "$STATE_FILE"
            touch "$AUTO_SENSOR_FILE"
        fi
    fi

    ACTION=disable

    CMD_STATE="disabled"
    SVC_STATE="disable"
    BIN_STATE="0"
    LOC_STATE="false"

    set_location

    # Executa os desligamentos com seus respectivos atrasos
    set_bluetooth &
    BT_JOB_PID=$!

    set_wifi &
    WIFI_JOB_PID=$!

    set_nfc disable

    notify "Sensor Privacy" "Tela desligada — BLOQUEADOS"
}

# Função que desbloqueia os sensores ao desbloquear a tela
unlock_sensors() {
    [ -f "$SCREEN_LOCK_FILE" ] || return 0

    # Cancela os desligamentos pendentes
    [ -n "$BT_JOB_PID" ] && kill "$BT_JOB_PID" 2>/dev/null
    [ -n "$WIFI_JOB_PID" ] && kill "$WIFI_JOB_PID" 2>/dev/null

    BT_JOB_PID=""
    WIFI_JOB_PID=""

    # Desbloqueia os sensores somente se o módulo os bloqueou
    if [ -f "$AUTO_SENSOR_FILE" ]; then
        SERVICE_CODE=$(get_service_code)

        if [ -n "$SERVICE_CODE" ]; then
            service call sensor_privacy "$SERVICE_CODE" i32 0
            rm -f "$STATE_FILE" "$AUTO_SENSOR_FILE"
        else
            notify "Sensor Privacy" "Erro: versão não reconhecida para restaurar os sensores"
        fi
    fi

    # Finaliza o estado de bloqueio
    rm -f "$SCREEN_LOCK_FILE"

    ACTION=enable

    CMD_STATE="enabled"
    SVC_STATE="enable"
    BIN_STATE="1"
    LOC_STATE="true"

    # Restaura os recursos
    set_location
    set_bluetooth
    set_wifi

    notify "Sensor Privacy" "Tela ligada — LIBERADOS"
}

# Função que reinicia o dispositivo automaticamente
auto_reboot() {
    REBOOT_AFTER=21600
    LOCKED_SINCE=0

    while true; do

        if is_device_idle_locked; then

            NOW=$(date +%s)

            if [ "$LOCKED_SINCE" -eq 0 ]; then
                LOCKED_SINCE=$NOW
            fi

            ELAPSED=$((NOW - LOCKED_SINCE))

            if [ "$ELAPSED" -lt 0 ]; then
                LOCKED_SINCE=$NOW
                ELAPSED=0
            fi

            if [ "$ELAPSED" -ge "$REBOOT_AFTER" ]; then

                notify "Auto Reboot" \
                    "Dispositivo bloqueado e inativo há 6 horas. Reiniciando..."

                sleep 15

                reboot 2>/dev/null
                sleep 5
                setprop sys.powerctl reboot 2>/dev/null

                break
            fi

        else
            LOCKED_SINCE=0
        fi

        sleep 30
    done
}

# Recupera o estado da tela durante a inicialização
BOOT_STATE=$(get_screen_state)

if [ "$BOOT_STATE" = "OFF" ]; then

    # Reinicia o controle da sessão anterior
    rm -f "$SCREEN_LOCK_FILE"

    lock_sensors

elif [ -f "$SCREEN_LOCK_FILE" ]; then

    unlock_sensors

fi
# Inicia o monitoramento de reboot
auto_reboot &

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
