# Réplica multisede con Ansible (Core 4G + IMS/VoLTE)

Guía para desplegar este stack en varias máquinas Ubuntu 22.04/24.04 de forma
repetible. Está basada en el despliegue real documentado en
[`despliegue-core4g-ims.md`](despliegue-core4g-ims.md).

## Enfoque

**Ansible orquesta; no reimplementa el instalador.**

- El repo ya incluye `backup-restore/bootstrap-fresh-host.sh`, idempotente, que
  cubre SO, Docker, MongoDB, Open5GS (17 NFs) y el stack compose del NMS.
- La instalación y configuración de IMS se hacen por la **API del NMS**
  (`/api/ims/install`, `/api/ims/configure`, `/api/ims/sync-subscribers`).
- Ansible aporta inventario, variables por sede, secretos (vault), orden,
  idempotencia y validación.

> No restaurar un *Full Backup* de una sede distinta como atajo: arrastra IPs,
> PLMN, abonados y certificados de la sede original. Úsalo solo para réplicas
> exactas.

## Requisitos previos

- Nodo de control Linux con `ansible-core` y las colecciones
  `community.docker`, `community.general`, `ansible.posix`.
- Acceso SSH por clave a cada host y `sudo` sin contraseña.
- Un **registro Docker** privado (Harbor, registry local o GHCR) para publicar
  las imágenes construidas una vez. Evita depender de npm/apt durante el
  despliegue y el problema de DNS intermitente de BuildKit.
- Resolución de nombres estable durante el despliegue (o registro, para no
  construir en destino).

## Parámetros por sede

Una fila por máquina, autocontenida (su propio MME/SGW/PGW, DNS, PCRF, IMS).

| Variable | Descripción | Sede A (ejemplo) | Sede B (ejemplo) |
|---|---|---|---|
| `site_id` | Identificador corto | `sede-a` | `sede-b` |
| `ansible_host` | IP de gestión / core | `192.168.100.223` | `192.168.100.230` |
| `core_ip` | IP de MME, SGW-U, P-CSCF, DNS y RTPEngine | `192.168.100.223` | `192.168.100.230` |
| `mcc` / `mnc` | PLMN (único por sede para no solaparse) | `001` / `01` | `001` / `02` |
| `tac` | Tracking Area Code | `1` | `1` |
| `internet_pool` | Pool APN `internet` (`ogstun`) | `192.168.200.0/24` | `192.168.210.0/24` |
| `ims_pool` | Pool APN `ims` (`ogstun2`) | `192.168.201.0/24` | `192.168.211.0/24` |
| `rtp_port_min` / `max` | Rango RTPEngine | `20000` / `40000` | `20000` / `40000` |
| `enb_ip` | eNB del sitio (firewall/ACL) | `192.168.100.224` | `192.168.100.231` |
| `pcrf_realm` | Realm real de `pcrf.conf` (Open5GS) | `localdomain` | `localdomain` |
| `nms_image_tag` | Tag/digest de la imagen backend | `vllarena/nms:2026.12.09` | ídem |
| `subscribers_csv` | Fuente de abonados de la sede | `files/sede-a/subscribers.csv` | `files/sede-b/subscribers.csv` |
| `admin_password` | Password inicial del NMS | *vault* | *vault* |
| `tls_cert` / `tls_key` | Certificado del NMS | *vault* | *vault* |

Derivados automáticamente:

- `ims_domain` = `ims.mnc<mnc,3>.mcc<mcc>.3gppnetwork.org`
- `epc_domain` = `epc.mnc<mnc,3>.mcc<mcc>.3gppnetwork.org` (solo DNS; **no** es
  el realm Rx de la PCRF).

## Inventario de ejemplo

```yaml
# inventory/hosts.yml
all:
  children:
    core4g:
      hosts:
        sede-a:
          ansible_host: 192.168.100.223
          site_id: sede-a
          mcc: "001"
          mnc: "01"
          tac: 1
          core_ip: 192.168.100.223
          internet_pool: 192.168.200.0/24
          ims_pool: 192.168.201.0/24
          rtp_port_min: 20000
          rtp_port_max: 40000
          enb_ip: 192.168.100.224
          subscribers_csv: files/sede-a/subscribers.csv
        sede-b:
          ansible_host: 192.168.100.230
          site_id: sede-b
          mcc: "001"
          mnc: "02"
          tac: 1
          core_ip: 192.168.100.230
          internet_pool: 192.168.210.0/24
          ims_pool: 192.168.211.0/24
          rtp_port_min: 20000
          rtp_port_max: 40000
          enb_ip: 192.168.100.231
          subscribers_csv: files/sede-b/subscribers.csv
```

```yaml
# group_vars/core4g.yml (sin secretos)
nms_repo_commit: "<sha-del-repo>"
registry: "registry.local"
nms_backend_image: "{{ registry }}/open5gs-nms-backend:{{ nms_image_tag }}"
nms_frontend_image: "{{ registry }}/open5gs-nms-frontend:{{ nms_image_tag }}"
pcrf_realm: localdomain
pcc_rules_static: false
```

Los secretos (`admin_password`, `.env`, claves TLS) van en
`group_vars/core4g/vault.yml` cifrado con `ansible-vault`.

## Estructura de roles

```text
deploy/ansible/
├── inventory/hosts.yml
├── group_vars/core4g.yml
├── group_vars/core4g/vault.yml
├── playbooks/site.yml
└── roles/
    ├── base_os/        # paquetes, swap, chrony, docker, ufw, python3.11
    ├── nms_deploy/     # repo, .env, pull de imágenes, compose up, healthy
    ├── nms_configure/  # API: install + configure + asserts
    ├── subscribers/    # CSV/YAML -> API (sin pcc_rule estáticas)
    └── verify/         # healthchecks, peers Diameter, conteos
```

## Playbook de ejemplo

```yaml
- name: Core 4G + IMS/VoLTE
  hosts: core4g
  become: true
  serial: 1                 # una sede cada vez; Install tarda
  any_errors_fatal: true
  roles:
    - base_os
    - nms_deploy
    - nms_configure
    - subscribers
    - verify
```

## Fases y tareas

### 1. `base_os`

- Ubuntu 22.04/24.04, `timezone`, `hostname`, `chrony`.
- Swap de 4 GB; `systemd-networkd-wait-online` deshabilitado.
- Docker + compose v2, rotación de logs; usuario en grupo `docker`.
- Python 3.11 + venv para PyHSS (en jammy).
- `ufw`: 22, 53, 8888, 3000/9099 (si se exponen), 3868, 3871, 5060/tcp+udp,
  2152/udp, 36412/sctp y `rtp_port_min–max/udp`.
- Drop-in `20-tun-capabilities.conf` (`CAP_NET_ADMIN`/`CAP_NET_RAW`).

### 2. `nms_deploy`

- `git clone` del commit fijado en `/opt/open5gs-nms`.
- Renderizar `.env` desde plantilla + vault (nunca desde el repo).
- `docker compose pull` + `up -d` (o `bootstrap-fresh-host.sh` en host limpio).
- `wait_for` del healthcheck/UI antes de continuar.

### 3. `nms_configure` (API)

```yaml
- name: Login
  ansible.builtin.uri:
    url: "http://{{ ansible_host }}:8888/api/auth/login"
    method: POST
    body_format: json
    body: { username: admin, password: "{{ admin_password }}" }
    status_code: 200

- name: IMS Install
  ansible.builtin.uri:
    url: "http://{{ ansible_host }}:8888/api/ims/install"
    method: POST
    timeout: 600
  register: install

- name: IMS Configure
  ansible.builtin.uri:
    url: "http://{{ ansible_host }}:8888/api/ims/configure"
    method: POST
    body_format: json
    body:
      pcscfIp: "{{ core_ip }}"
      pcscfPort: 5060
      icscfIp: 127.0.1.1
      icscfPort: 4060
      scscfIp: 127.0.1.2
      scscfPort: 6060
      rtpEngineIp: "{{ core_ip }}"
      rtpPortMin: "{{ rtp_port_min }}"
      rtpPortMax: "{{ rtp_port_max }}"
      dnsIp: "{{ core_ip }}"
      mcc: "{{ mcc }}"
      mnc: "{{ mnc }}"
    timeout: 600
```

> La cookie de sesión la gestiona `uri` si se usa `ansible.builtin.uri` con
> `cookies`/`follow_redirects` o un `curl` con cookie jar; valida el mecanismo
> contra `http://<host>:8888/api/auth/login` antes de automatizar.

### 4. `subscribers`

- Fuente: CSV/YAML por sede (`imsi,msisdn,k,opc,apn_internet_ip,apn_ims_ip`).
- Alta vía `POST /api/subscribers` (o `mongoimport` si se gestiona Mongo aparte).
- **Sin `pcc_rule` estáticas.** Defaults correctos: `internet` QCI9, `ims` QCI5.
- `POST /api/ims/sync-subscribers` y comprobar `synced == N`.

### 5. `verify`

- `GET /api/ims/status`: `installed`, `imsSubscribers`, servicios activos.
- 17 NFs Open5GS activas; MongoDB, Redis, MariaDB, BIND.
- Peers Diameter `I_Open` (S6a, Cx, Rx).
- Prueba con dos UE del sitio: attach, registro IMS y llamada real.

## Checklist de aceptación por host

- [ ] `docker ps` del NMS `healthy`; UI responde `200`.
- [ ] `11–12` servicios IMS activos.
- [ ] `pcscf.cfg`: `#!subst "/PCRF_REALM/localdomain/g"`.
- [ ] `/opt/pyhss/lib/diameter.py` con `Extracted msisdn` (parche UAR).
- [ ] Abonados sin `pcc_rule`; `synced = N`.
- [ ] `registeredUes` = número de UE de prueba.
- [ ] Peers `R_Open` / `I_Open`.
- [ ] Llamada: `INVITE → 200 OK → ACK → BYE 200 OK`, QCI1 creado por Rx.
- [ ] Backup inicial guardado y etiquetado.

## Trampas conocidas (encódalas como asserts)

1. **Realm Rx**: debe ser el `Realm` de `pcrf.conf` (`localdomain`), no el
   dominio EPC; si no, `AAR` → `3002` y llamadas `488`.
2. **UAR MSISDN**: sin el parche, los UE con IMPU por MSISDN se quedan en `401`.
3. **Reinicio de P-CSCF**: rompe IPsec; exige re-registro de los UE.
4. **`pcc_rule` estáticas**: `E_RABFailedToSetupList` / `No Create Bearer Response`
   y EBIs huérfanos en el MME.
5. **PyHSS en jammy**: Python 3.11 + venv; si el peer Cx queda `Closed`,
   reiniciar `kamailio-icscf`.
6. **Build Docker**: con el DNS del host apuntando a BIND, usar
   `docker-compose.hostnet-build.yml` o imágenes de registro.
7. **No clonar MongoDB** de otra sede: abonados, IPs y estado IMS son locales.
8. **Certificados TLS** propios por sede.

## Secretos y versionado

- `.env`, `data/`, `nginx/certs/*.key`, `logs/`, `backups/` están en
  `.gitignore`; no forzar su inclusión.
- Usar `ansible-vault` para `.env`, passwords y claves; nunca en `group_vars`
  en claro.
- Fijar commit del repo y tags/digests de imágenes para despliegues repetibles.

## Decisiones pendientes antes de escribir los roles

1. Número de máquinas y sedes; ¿una eNB por sede?
2. ¿Mismo PLMN en todas o PLMN distinto? (recomendado: distinto).
3. ¿Hosts limpios o con Docker/Open5GS ya instalados?
4. ¿Registro Docker disponible? ¿Cuál?
5. ¿Origen de abonados por sede (CSV/YAML) y rangos de IMSI?
6. ¿NMS UI por máquina (recomendado) o instancia central?
