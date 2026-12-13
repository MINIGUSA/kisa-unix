# SNMP 공용 (U-59~U-61). snmpd.conf 의 유효 줄
snmp_conf() { echo "${KISA_SNMPD_CONF:-${ETC}/snmp/snmpd.conf}"; }
snmp_lines() { local c; c="$(snmp_conf)"; [ -r "$c" ] && grep -vE '^[[:space:]]*(#|$)' "$c"; }
