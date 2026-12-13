# FTP 서버 공용 (U-53~U-57)
vsftpd_conf() { ls "${ETC}/vsftpd/vsftpd.conf" "${ETC}/vsftpd.conf" 2>/dev/null | head -n 1; }
proftpd_conf() { ls "${ETC}/proftpd.conf" "${ETC}/proftpd/proftpd.conf" 2>/dev/null | head -n 1; }
vsftpd_get() { awk -F= -v k="$1" '{ sub(/#.*/, "") } { gsub(/[ \t]/, "", $1) } tolower($1) == tolower(k) { v = $2; gsub(/^[ \t]+|[ \t]+$/, "", v) } END { print v }' "$(vsftpd_conf)" 2>/dev/null; }
ftp_present() { local o=""; [ -n "$(vsftpd_conf)" ] && o="vsftpd"; [ -n "$(proftpd_conf)" ] && o="$o proftpd"; printf '%s' "${o# }"; }
