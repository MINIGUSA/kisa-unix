fixture_env() {
    export KISA_PASSWD="$1/passwd" KISA_GROUP="$1/group" KISA_LOGIN_DEFS="$1/login.defs" KISA_SHADOW="$1/shadow"
    export KISA_PAM_SYSTEM_AUTH="$1/system-auth" KISA_PAM_PASSWORD_AUTH="$1/password-auth" KISA_TEST_MODE=1 KISA_AUTHSELECT_MANAGED=0
}
