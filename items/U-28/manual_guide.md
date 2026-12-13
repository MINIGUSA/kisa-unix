# U-28 접속 IP 및 포트 제한 — 수동 조치

허용할 IP 는 사이트마다 다르므로 자동 조치하지 않습니다. 잘못 적용하면 원격 접속이 끊기므로 **콘솔을 확보한 뒤** 진행합니다.

firewalld (RHEL 9 권장) — 관리용 zone 에 허용 IP 를 묶고 SSH 를 거기서만 연다:
```bash
firewall-cmd --permanent --new-zone=mgmt
firewall-cmd --permanent --zone=mgmt --add-source=<관리 PC IP 또는 대역>
firewall-cmd --permanent --zone=mgmt --add-service=ssh
firewall-cmd --permanent --zone=public --remove-service=ssh
firewall-cmd --permanent --zone=public --remove-service=cockpit   # 쓰지 않으면
firewall-cmd --reload
```
또는 rich rule: `firewall-cmd --permanent --zone=public --add-rich-rule='rule family=ipv4 source address=<IP> service name=ssh accept'`

되돌리기: 위 명령의 add/remove 를 반대로 하고 `--reload`. 적용 전에 `firewall-cmd --list-all-zones > /root/fw-before.txt` 로 백업하세요.

참고: RHEL 9 는 TCP Wrapper(hosts.allow/deny)가 없어 가이드의 해당 방식은 효과가 없습니다.
