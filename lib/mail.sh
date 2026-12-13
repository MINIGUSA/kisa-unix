# 메일 서비스(MTA) 공용 (U-45~U-48, U-62)
#   mta_present: 설치된 MTA 이름(sendmail·postfix·exim). 없으면 빈 값
mta_present() {
    local out=""
    [ -n "$(pkg_installed sendmail)" ] || [ -f "${ETC}/mail/sendmail.cf" ] && out="$out sendmail"
    [ -n "$(pkg_installed postfix)" ] || [ -f "${ETC}/postfix/main.cf" ] && out="$out postfix"
    [ -n "$(pkg_installed exim)" ] || [ -f "${ETC}/exim/exim.conf" ] && out="$out exim"
    printf '%s' "${out# }"
}
# postconf_get <키>  postfix 실효값 (postconf 가 있으면 실제, 없거나 테스트면 main.cf 마지막 값)
postconf_get() {
    if [ -z "${KISA_TEST_MODE:-}" ] && command -v postconf >/dev/null 2>&1; then postconf -h "$1" 2>/dev/null; return; fi
    local v
    v="$(awk -F= -v k="$1" '{ sub(/#.*/, ""); gsub(/^[ \t]+|[ \t]+$/, "", $1) } $1 == k { v = $2; gsub(/^[ \t]+|[ \t]+$/, "", v) } END { print v }' "${ETC}/postfix/main.cf" 2>/dev/null)"
    if [ -z "$v" ]; then   # main.cf 에 없으면 postfix 3.5 기본값 (postconf -d, Rocky 9 실측)
        case "$1" in
            smtpd_relay_restrictions) v="permit_mynetworks permit_sasl_authenticated defer_unauth_destination" ;;
            disable_vrfy_command) v="no" ;;
        esac
    fi
    printf '%s\n' "$v"
}
sendmail_opt() { awk '/^O[ \t]*PrivacyOptions/ { sub(/^O[ \t]*PrivacyOptions[ \t]*=?[ \t]*/, ""); print }' "${ETC}/mail/sendmail.cf" 2>/dev/null | tail -n 1; }
