# tests/run_tests.sh 가 source 한다:  fixture_env <fixture 디렉터리>
fixture_env() {
    export KISA_SSHD_CONFIG="$1/sshd_config" KISA_TEST_MODE=1 KISA_TEST_SERVICES="ssh"
}
