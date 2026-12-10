# Core 4G + IMS/VoLTE + NMS — Estado del despliegue

**Fecha:** 2026-12-05 · **Actualizado:** 2026-12-09  
**Host:** `192.168.100.223` (`CORE4G-NMS1`) — Ubuntu 22.04.5 LTS (jammy)  
**Operador:** `SOMO4G-IA` — PLMN `00101` — TAC `1`

> **Nota:** las credenciales se omiten a propósito. Consúltalas en el `.env`
> del NMS y en el vault del operador.

---

## 1. Accesos

| Servicio | URL | Usuario | Contraseña |
|---|---|---|---|
| NMS (Open5GS NMS) | `http://192.168.100.223:8888` | `admin` | *(ver `.env` / vault)* |
| Portainer CE | `https://192.168.100.223:9443` | `admin` | *(ver `.env` / vault)* |
| Grafana | `http://192.168.100.223:3000` | `admin` | *(ver `.env` / vault)* |
| Prometheus | `http://192.168.100.223:9099` | — | — |

SSH: `telecomunicaciones@192.168.100.223` (clave instalada; sudo con credenciales del vault).

---

## 2. Arquitectura desplegada

- **Open5GS 2.8.0~jammy5** instalado en el host (PPA), 4G + funciones 5G.
- **MongoDB 8.0.38** en el host, base de datos `open5gs`.
- **Docker 29.10.1** + **Compose v5.8.1**.
- Contenedores:
  - `open5gs-nms-nginx`, `open5gs-nms-frontend`, `open5gs-nms-backend` (NMS).
  - `open5gs-prometheus`, `open5gs-grafana` (monitorización).
  - `portainer` (gestión Docker).
- Todos con `restart: unless-stopped` (Portainer `always`).
- El core **no está contenerizado**: los NFs corren como servicios systemd en el host.

### Servicios Open5GS

17 unidades `open5gs-*` activas: `amfd`, `ausfd`, `bsfd`, `hssd`, `mmed`,
`nrfd`, `nssfd`, `pcfd`, `pcrfd`, `scpd`, `seppd`, `sgwcd`, `sgwud`, `smfd`,
`udmd`, `udrd`, `upfd`. En este despliegue se usan las 4G; las 5G quedan
instaladas y activas.

### Servicios IMS/VoLTE

| Servicio | Función | Estado |
|---|---|---|
| `kamailio-pcscf` | P-CSCF (`192.168.100.223:5060`) | activo |
| `kamailio-icscf` | I-CSCF (`127.0.1.1:4060`) | activo |
| `kamailio-scscf` | S-CSCF (`127.0.1.2:6060`) | activo |
| `kamailio-smsc` | SMSC IMS (`192.168.100.223:7090`) | activo |
| `pyhss-hss` | HSS Cx (PyHSS) | activo |
| `pyhss-diameter` | Diameter Cx (`127.0.1.3:3868`) | activo |
| `pyhss-api` | API REST PyHSS (`127.0.0.1:8080`) | activo |
| `pyhss-metrics` | Métricas PyHSS | activo |
| `mariadb` | BD `ims_hss_db` (`127.0.0.1:3306`) | activo |
| `redis-server` | Redis 7.4.1 (`127.0.0.1:6379`) | activo |
| `bind9` | DNS autoritativo/recursivo (`192.168.100.223:53`) | activo |
| `rtpengine-daemon` | Media relay (`20000–40000/udp`) | activo |

Dominio IMS: `ims.mnc001.mcc001.3gppnetwork.org`.

---

## 3. Configuración de red del core

| Parámetro | Valor |
|---|---|
| PLMN (MCC/MNC) | `001` / `01` |
| TAC | `1` |
| MME GID / Code | `2` / `1` |
| S1-MME (S1AP) | `192.168.100.223:36412` (SCTP) |
| S1-U (GTP-U) | `192.168.100.223:2152` (UDP) |
| APN `internet` | `192.168.200.0/24`, gateway `192.168.200.1`, `ogstun` |
| APN `ims` | `192.168.201.0/24`, gateway `192.168.201.1`, `ogstun2` |
| DNS de UEs (APN internet) | `8.8.8.8`, `8.8.4.4` |
| DNS de UEs (APN ims) | `192.168.100.223` (BIND) |
| NAT | `MASQUERADE` de `192.168.200.0/24` y `192.168.201.0/24` por `ens18` |
| `ip_forward` | activo y persistente |
| MTU UE | `1400` (MSS clamp 1360) |

Reglas de firewall/NAT persistidas con `netfilter-persistent` (`/etc/iptables/rules.v4`).
`ufw` inactivo; política `INPUT ACCEPT`.

### Direccionamiento IMS

| Elemento | Dirección |
|---|---|
| P-CSCF SIP | `192.168.100.223:5060` (TCP/UDP) |
| P-CSCF Rx (Diameter) | `192.168.100.223:3871` |
| I-CSCF | `127.0.1.1:4060` (SIP), `127.0.1.1:3869` (Diameter) |
| S-CSCF | `127.0.1.2:6060` (SIP), `127.0.1.2:3870` (Diameter) |
| PyHSS Cx | `127.0.1.3:3868` |
| PCRF Gx/Rx | `127.0.0.9:3868` |
| RTPEngine | `192.168.100.223`, rango `20000–40000/udp` |
| BIND | `192.168.100.223:53` |

---

## 4. QoS configurada

### APN `internet`

| QCI | ARP | MBR/GBR | Cap/Vuln |
|---|---|---|---|
| 9 (por defecto) | 8 | 1 Gbps (AMBR “ilimitado”) | deshabilitado |
| 1 (dedicado) | 2 | 128 / 128 Kbps | habilitado |
| 2 (dedicado) | 4 | 512 / 512 Kbps | habilitado |

### APN `ims`

| QCI | ARP | MBR/GBR | Cap/Vuln |
|---|---|---|---|
| 5 (por defecto) | 1 | 3850 / 1530 Kbps (DL/UL) | deshabilitado |
| 1 (dedicado) | 2 | 128 / 128 Kbps | habilitado |
| 2 (dedicado) | 4 | 512 / 512 Kbps | habilitado |

Los QCI 1 y 2 **no** se provisionan como `pcc_rule` estáticas en el abonado
(2026-12-10). Antes se declaraban así y el SMF intentaba crear bearers
dedicados durante el attach; la eNB los rechazaba
(`E_RABFailedToSetupList` / `No Create Bearer Response`) y quedaban contextos
EBI huérfanos en el MME. Ahora el QCI1 se crea dinámicamente cuando el P-CSCF
autoriza la voz por Rx (`AAR` → PCRF → Gx `Charging-Rule-Install` → SMF → MME),
que es el flujo estándar de VoLTE y el que ya funcionó en la llamada real.

---

## 5. Abonados provisionados

| UE | IMSI | MSISDN | K / OPc | AMF | IP `internet` | IP `ims` |
|---|---|---|---|---|---|---|
| UE1 | `001010000008476` | `00008476` | 32 ceros | `8000` | `192.168.200.76` | `192.168.201.76` |
| UE2 | `001010000011069` | `00011069` | 32 ceros | `8000` | `192.168.200.69` | `192.168.201.69` |

Ambos con las dos sesiones (`internet` + `ims`) e IPs estáticas. Sin `pcc_rule`
estáticas: el QCI1 de voz se instala dinámicamente por Rx.

### Identidades IMS en PyHSS

Cada abonado tiene tres IMPUs en `default_ifc.xml`:

- `sip:<MSISDN>@ims.mnc001.mcc001.3gppnetwork.org`
- `tel:<MSISDN>`
- `sip:<IMSI>@ims.mnc001.mcc001.3gppnetwork.org`

El IMPI es `<IMSI>@ims.mnc001.mcc001.3gppnetwork.org`.

---

## 6. Verificaciones realizadas

### Core 4G

- 17 NFs Open5GS activas tras reinicio.
- `ogstun` con `192.168.200.1/24` y `ogstun2` con `192.168.201.1/24`.
- NAT y reglas `FORWARD` activas y persistidas tras reinicio.
- Gx conectado: `smf.localdomain` ↔ `pcrf.localdomain` (SCTP/3868).
- NMS: `http://127.0.0.1:8888/` → 200; `/api/health` → `{"status":"ok"}`.
- Login NMS correcto; 2 abonados visibles en API y MongoDB.
- Contenedores NMS/frontend/backend `healthy`; Grafana, Prometheus y Portainer accesibles.
- Reloj sincronizado (`Europe/Madrid`).

### IMS / VoLTE

- `/api/ims/status`: `installed=true`, `imsEnabled=true`, `imsSubscribers=2`,
  `dnsConfigured=true`, `smfImsConfigured=true`, 11 servicios IMS activos.
- Peers Diameter:
  - P-CSCF ↔ PCRF (Rx, app `16777236`): `I_Open`.
  - I-CSCF ↔ PyHSS (Cx, app `16777251`): `I_Open`.
  - S-CSCF ↔ PyHSS (Cx, app `16777251`): `I_Open`.
- DNS del host: `ims.mnc001.mcc001.3gppnetwork.org → 127.0.1.1`; resolución externa OK.
- Registro IMS completo validado con UE1 y UE2:
  - Primer `REGISTER` → `401 Unauthorized` con `algorithm=AKAv1-MD5`.
  - Segundo `REGISTER` con respuesta AKA calculada (K/OPc = ceros) → `200 OK`.
  - `P-Associated-URI` devuelve las tres identidades (SIP-MSISDN, TEL y SIP-IMSI).
  - `Service-Route: <sip:orig@scscf.ims...:6060;lr>`.
- Contactos de prueba eliminados; `registeredUes=0`, `activeUes=0`.

### Llamada VoLTE real — diagnóstico y fix del realm Rx (2026-12-09)

Síntoma: los UE se registraban en IMS, pero al llamar no sonaba; el P-CSCF
registraba `IMS: AAR failed Orig` y devolvía `488` antes de llegar al destino.

Diagnóstico:

- Captura Diameter en el P-CSCF/PCRF (`tcpdump` + `tshark`).
- El AAR salía con `Destination-Realm = epc.mnc001.mcc001.3gppnetwork.org`.
- La PCRF respondía `DIAMETER_UNABLE_TO_DELIVER (3002)` y su log mostraba
  `ROUTING ERROR 'Message for another realm/host'`.
- Causa: el P-CSCF usaba el realm EPC, pero todos los NFs de Open5GS
  (SMF/HSS/MME/PCRF) anuncian el realm `localdomain`.

Fix aplicado en `/etc/kamailio_pcscf/pcscf.cfg` (línea 36):

```diff
- #!subst "/PCRF_REALM/epc.mnc001.mcc001.3gppnetwork.org/g"
+ #!subst "/PCRF_REALM/localdomain/g"
```

- Backup: `/etc/kamailio_pcscf/pcscf.cfg.bak-20261209-121934`.
- Reinicio de `kamailio-pcscf`; el peer Rx queda `I_Open`.
- **Importante:** reiniciar el P-CSCF invalida las SA IPsec/TCP de los UE.
  Hay que forzar su re-registro (modo avión o reinicio del cliente IMS) para
  que vuelvan a registrar y se pueda llamar.
- Resultado: `INVITE` → `200 OK` → `ACK`, conversación de ~73 s y
  `BYE` → `200 OK`; sin `ROUTING ERROR` en la PCRF.

### Prueba de reinicio completo (2026-12-05)

Reinicio controlado del host (`systemctl reboot`) y verificación posterior:

- SSH disponible a los ~70 s.
- 17 unidades `open5gs-*` activas (las 4G arrancan solas).
- 12 servicios IMS activos: `bind9`, `mariadb`, `redis-server`,
  `rtpengine-daemon`, `pyhss-{hss,diameter,api,metrics}`,
  `kamailio-{pcscf,icscf,scscf,smsc}`.
- Peers Diameter reconectados solos: P-CSCF↔PCRF `R_Open`,
  I-CSCF↔PyHSS `I_Open`, S-CSCF↔PyHSS `I_Open`.
- DNS: `ims.mnc001.mcc001.3gppnetwork.org → 127.0.1.1` y resolución externa OK.
- NMS: nginx/frontend/backend `healthy`; `/api/ims/status` devuelve
  `installed=true`, `imsEnabled=true`, `imsSubscribers=2`, `configStale=false`,
  los 11 servicios IMS en `true`.
- Registro AKA completo repetido con UE1 y UE2 tras el reinicio:
  `REGISTER 1 → 401 (AKAv1-MD5)`, `REGISTER 2 → 200 OK` en ambos.

Nota: tras el arranque, `open5gs-hssd` y `open5gs-pcrfd` pueden tardar uno o
dos minutos en quedar `active` por el drop-in `10-mongo-boot-race.conf`
(esperan a MongoDB). No es un fallo: acaban arrancando solos.

---

## 7. Fase 2 — eNB y validación radio (completada 2026-12-09)

La eNB real es **`192.168.100.224`** (no `.123`, que sigue inaccesible). El MME
la acepta y mantiene S1-MME/S1-U:

- `S1-MME` y `S1-U`: `connectedEnodebs` con `ip=192.168.100.224`,
  `setupSuccess=true`, `plmn=00101`.
- UE1 y UE2 adheridos con sesiones `internet` + `ims` y IPs `.76`/`.69`.
- Ambos UE registrados en IMS (S-CSCF) con IPsec/contacto por la APN `ims`.
- **Llamada VoLTE real UE1 ↔ UE2 completada**: `INVITE` → `200 OK` → `ACK`,
  conversación de ~73 s y `BYE` → `200 OK`.

Configuración usada en la eNB:

- **MME / S1-MME:** `192.168.100.223`, puerto `36412` (SCTP).
- **SGW-U / S1-U:** `192.168.100.223`, puerto `2152` (UDP).
- **PLMN:** `00101`; **TAC:** `1`; **APNs:** `internet`, `ims`.

### Recomendaciones

- **Reservar `192.168.100.223` en el DHCP** del router. Si cambia la IP, MME y
  SGW-U no podrán arrancar (los binds usan esa dirección).
- **Hecho (2026-12-10):** eliminadas las `pcc_rule` estáticas QCI1/QCI2 de las
  cuatro sesiones (`internet` e `ims` de ambos UE) con
  `{\$set: {"slice.\$[].session.\$[].pcc_rule": []}}`. Backup previo:
  `/root/backups-pccrule/subscribers-20261210-080610.json`. Queda pendiente
  confirmar en el próximo attach que ya no hay `E_RABFailedToSetupList`.
- **Parches ya persistidos en el instalador** (`ims-controller.ts`,
  `open5gs-nms-backend`), para que un futuro `Install`/`Configure` no los
  revierta:
  - El realm Rx del P-CSCF ya no se deriva del dominio EPC: se lee el `Realm`
    real de `/etc/freeDiameter/pcrf.conf` (`localdomain`) y se emite
    `#!subst "/PCRF_REALM/localdomain/g"`.
  - Nuevo paso idempotente en `Install` que aplica el parche UAR-MSISDN a
    `/opt/pyhss/lib/diameter.py` (acepta IMPU `sip:`/`tel:` basada en MSISDN,
    no solo IMSI de 15 dígitos).
  - Despliegue aplicado el 2026-12-09: como el cambio solo surte efecto en la
    próxima imagen, se parcheó también
    `/app/dist/interfaces/rest/ims-controller.js` **dentro del contenedor**
    (capa escribible, sobrevive a reinicios) y se reinició el backend
    (`healthy`, UI `200`, `registeredUes=2`, peer Rx `I_Open`).
  - La reconstrucción de imagen sigue pendiente: el DNS de BuildKit es
    intermitente (2026-12-10: `npm install` ya resolvió, pero la fase runtime
    falló con `Could not resolve host: pgp.mongodb.com`; el host resuelve sin
    problema). Cuando haya egreso estable desde Docker:
    `COMPOSE_BAKE=false docker compose -f docker-compose.yml -f docker-compose.hostnet-build.yml build backend && docker compose up -d backend`
    (el override de red de host es necesario porque el DNS del host apunta a
    BIND y el build en bridge no lo resuelve). Tras reconstruir, el `dist`
    caliente deja de hacer falta: el `src` ya contiene ambos parches.
  - **Aviso:** si alguien recrea el contenedor sin reconstruir la imagen
    (`docker compose up -d backend`), se pierde el parche del `dist` y vuelve
    el realm `epc...`/el UAR sin MSISDN hasta que se reconstruya. Un
    `docker restart` (o un reinicio del host) NO lo pierde.

---

## 8. Ficheros y copias relevantes

| Ruta | Contenido |
|---|---|
| `/opt/open5gs-nms/.env` | Configuración del NMS (contraseña, TZ, Mongo, autoconfig off) |
| `/opt/open5gs-nms/docker-compose.yml` | Servicios Docker del NMS/monitorización |
| `/etc/open5gs/*.yaml` | Configuración de los NFs Open5GS |
| `/etc/open5gs/smf.yaml` | Sesión IMS `192.168.201.0/24`, `dns` y `p-cscf` |
| `/etc/open5gs/upf.yaml` | Sesión IMS `192.168.201.0/24` en `ogstun2` |
| `/etc/freeDiameter/{smf,pcrf,hss,mme}.conf` | Peers Diameter |
| `/etc/kamailio_pcscf/` | Configuración P-CSCF, `pcscf.xml` (Rx), rutas SIP |
| `/etc/kamailio_pcscf/pcscf.cfg.bak-20261209-121934` | Backup previo al fix del realm Rx |
| `/opt/open5gs-nms/backend/src/interfaces/rest/ims-controller.ts` | Genera `pcscf.cfg`; fix del realm Rx + parche UAR-MSISDN persistidos |
| `/opt/open5gs-nms/backend/src/interfaces/rest/ims-controller.ts.bak-20261209-123529` | Backup previo a persistir los parches |
| `/etc/kamailio_icscf/` | Configuración I-CSCF, `icscf.xml` (Cx) |
| `/etc/kamailio_scscf/` | Configuración S-CSCF, `scscf.xml` (Cx) |
| `/etc/kamailio_smsc/` | Configuración SMSC IMS |
| `/opt/pyhss/config.yaml` | Configuración PyHSS (HSS, BD, Redis, API) |
| `/opt/pyhss/lib/diameter.py` | Lógica Diameter Cx (UAR/LIR/MAR/SAR) |
| `/opt/pyhss/lib/diameter.py.bak-*` | Copia previa al parche UAR MSISDN |
| `/etc/bind/zones/ims.mnc001.mcc001.3gppnetwork.org.zone` | Zona DNS IMS |
| `/etc/systemd/resolved.conf.d/99-dns.conf` | DNS global → BIND |
| `/etc/hosts` | `pcrf.localdomain`, `hss.ims...` |
| `/etc/iptables/rules.v4` | NAT/FORWARD persistentes |
| `/etc/sysctl.d/99-open5gs-nat.conf` | `ip_forward` persistente |
| `/etc/systemd/network/99-open5gs.network` | `ogstun` con `192.168.200.1/24` |
| `/etc/systemd/system/open5gs-upfd.service.d/` | Capacidades TUN y direcciones de pools |
| `/etc/systemd/system/pyhss-*.service.d/10-python311.conf` | Ejecuta PyHSS con Python 3.11 (venv) |
| `/etc/systemd/system/open5gs-mongo-ready.service` | Barrera de arranque de MongoDB |
| `/root/backups-ims-20261204-160402` | Backup previo a los cambios IMS |
| `/home/telecomunicaciones/DESPLIEGUE-CORE4G.md` | Este documento |

### Cambios de mantenimiento aplicados

- Drop-in `20-tun-capabilities.conf` con `CAP_NET_ADMIN`/`CAP_NET_RAW` para que
  el UPF (usuario `open5gs`) pueda abrir `ogstun`/`ogstun2`.
- `/etc/systemd/network/99-open5gs.network` ajustado al pool real
  (`192.168.200.1/24`) para eliminar la dirección por defecto `10.45.0.1/16`.
- `systemd-networkd-wait-online` deshabilitado; se usa
  `NetworkManager-wait-online` (la interfaz `ens18` la gestiona NetworkManager).
- `db_uri` de los NFs unificado a `mongodb://127.0.0.1:27017/open5gs` (evita
  resolución DNS de `localhost` durante el arranque).
- `open5gs-mongo-ready.service` desacoplado de `docker.service`: MongoDB es
  nativo del host y el core no debe esperar al daemon de Docker para arrancar.
- `systemd-networkd-wait-online` ya no queda en estado `failed`.

- 2026-12-10: `pcc_rule` QCI1/QCI2 eliminadas de los abonados (ver §7). Backup
  Mongo en `/root/backups-pccrule/`.

### Ajustes específicos de Ubuntu 22.04 (jammy)

- **Python 3.11** instalado desde `ppa:deadsnakes/ppa` y venv
  `/opt/pyhss-venv`; drop-ins `10-python311.conf` en las cuatro unidades
  `pyhss-*` para que PyHSS arranque con 3.11 (PyHSS requiere ≥3.11).
- **Redis 7.4.1** instalado desde `ppa:redislabs/redis`; jammy trae Redis 6.0,
  que no soporta `BLMPOP` y hacía fallar el consumo de la cola Diameter.
- **DNS**: NetworkManager `ens18` con `ipv4.dns=192.168.100.223` e
  `ipv4.ignore-auto-dns=yes`; `/etc/resolv.conf` apunta a
  `/run/systemd/resolve/resolv.conf`; BIND resuelve la zona IMS y actúa como
  recursivo para el resto.
- **`pcrf.localdomain`** añadido a `/etc/hosts` (`127.0.0.9`), porque el PCRF
  escucha en `127.0.0.9:3868` y el P-CSCF resuelve el peer Rx por nombre.
- **Swap**: `/swapfile` y `/swapfile2` de 2 GB cada uno, persistidos en
  `/etc/fstab` (4 GB totales).
- **Parche PyHSS UAR MSISDN**: `Answer_16777216_300()` buscaba el usuario del
  UAR solo como IMSI (`username.split('@')[0]`). Con IMPU basada en MSISDN
  devolvía `5001 USER_UNKNOWN`. El parche acepta IMPI/IMPU con prefijo
  `sip:`/`tel:`, detecta IMSI de 15 dígitos y, si no, busca por MSISDN.
  Copia de seguridad en `/opt/pyhss/lib/diameter.py.bak-*`.

### Notas de operación

- `kamcmd` requiere root; desde el contenedor NMS se usa:
  ```bash
  docker exec -i open5gs-nms-backend nsenter -t 1 -m -u -i -p -- \
    bash -c 'kamcmd -s unix:/run/kamailio_scscf/kamailio_ctl ulscscf.showimpu sip:00008476@ims.mnc001.mcc001.3gppnetwork.org'
  ```
- Para desregistrar un IMPU de prueba:
  ```bash
  kamcmd -s unix:/run/kamailio_scscf/kamailio_ctl regscscf.dereg_impu sip:00008476@ims.mnc001.mcc001.3gppnetwork.org
  ```
- Si se reinicia `pyhss-hss`/`pyhss-diameter`, los peers Cx pueden tardar en
  reconectar; si el I-CSCF queda en `Closed`, reiniciar `kamailio-icscf`.
- El `usrloc` del S-CSCF usa `db_mode=1` (write-through) en la BD `scscf`.
  Un registro de prueba sobrevive al reinicio de `kamailio-scscf`; para dejar
  el estado limpio hay que borrar las tablas y reiniciar:
  ```bash
  mysql -e "DELETE FROM contact; DELETE FROM impu_contact; DELETE FROM impu_subscriber; DELETE FROM impu;" scscf
  systemctl restart kamailio-scscf
  ```
- Tras un `reboot`, el backend del NMS puede mostrar `unhealthy` durante ~1–2
  minutos por la carga de arranque; el healthcheck se recupera solo y nginx
  vuelve a `200`.
- El realm Rx del P-CSCF debe ser `localdomain` (el mismo que anuncia la PCRF
  de Open5GS). Si se regenera `pcscf.cfg`, comprobar
  `#!subst "/PCRF_REALM/localdomain/g"`; de lo contrario el AAR fallará con
  `3002` y las llamadas devolverán `488`.
- Tras reiniciar `kamailio-pcscf`, los UE deben re-registrarse (modo avión)
  porque se pierden las SA IPsec/TCP.
