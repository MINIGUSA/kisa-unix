fixture_env() {
    export KISA_PAM_SU="$1/su" KISA_PASSWD="$1/passwd" KISA_GROUP="$1/group" KISA_LOGIN_DEFS="$1/login.defs"
    export KISA_PAM_MODDIR="$(cd "$1/../../pam-moddir" && pwd)" KISA_TEST_MODE=1
    # su 권한은 가짜 파일로: stat 결과 대신 su.stat 을 쓰도록 KISA_SU_BIN 에 빈 파일을 만들고 권한을 입힌다
    local m g; read -r m _ g < "$1/su.stat"; : > "$1/su.bin"; chmod "$m" "$1/su.bin" 2>/dev/null
    export KISA_SU_BIN="$1/su.bin" KISA_SU_GROUP_OVERRIDE="$g"
}
