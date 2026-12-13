# U-04 비밀번호 파일 보호 — 수동 조치

자동 조치 대상이 아닙니다. `pwconv` 는 모든 계정의 비밀번호 저장 위치를 한꺼번에 바꾸므로 사람이 확인하고 실행합니다.

1. 백업: `cp -p /etc/passwd /etc/passwd.bak; cp -p /etc/shadow /etc/shadow.bak 2>/dev/null`
2. 적용: `pwconv`
3. 확인: `awk -F: '$2!="x"' /etc/passwd` 결과가 비어 있어야 합니다. `pwck -r` 로 오류가 없는지 확인합니다.
4. 되돌리기: 백업 파일을 `cat /etc/passwd.bak > /etc/passwd` 로 덮어씁니다.
