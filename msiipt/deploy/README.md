# Grafana 볼륨 백업

Grafana 12.2.9를 13.4.1로 올리기 전에 하는 백업입니다. 13.4.1을 처음 켜면 데이터베이스가 새 형식으로 바뀌므로, 12.2.9로 되돌리려면 이 백업 파일이 필요합니다.

서버에서 지금 쓰는 `docker-compose.yml`이 있는 폴더로 이동한 뒤, Grafana를 띄운 계정으로 실행합니다. 2번부터는 Grafana가 멈춥니다.

## 1. 볼륨 이름 확인

```bash
podman inspect grafana --format '{{range .Mounts}}{{.Name}} {{.Destination}}{{end}}'
```

아래처럼 나오면 정상입니다.

```
grafana_grafana-data /var/lib/grafana
```

- **볼륨 이름이 다르면:** 3번 명령의 `grafana_grafana-data`를 그 이름으로 바꿉니다.
- **아무것도 나오지 않으면:** 여기서 멈춥니다. 데이터가 볼륨이 아니라 컨테이너 안에 있다는 뜻이라, 2번을 실행하면 데이터가 지워집니다.

## 2. Grafana 내리기

```bash
podman compose down
```

`-v` 옵션은 붙이지 않습니다. 볼륨까지 지워집니다.

## 3. 볼륨을 파일로 내보내기

```bash
podman volume export grafana_grafana-data -o grafana-data-12.2.9.tar
```

## 4. 백업 파일 확인

```bash
tar -tvf grafana-data-12.2.9.tar | grep grafana.db
```

`grafana.db`가 보이고 크기가 0보다 크면 백업이 끝난 것입니다. 이 파일은 업그레이드 결과를 확인할 때까지 지우지 않습니다.

업그레이드 순서와 12.2.9로 되돌리는 방법은 같은 폴더의 `docker-compose.yml` 위쪽 주석에 있습니다.
