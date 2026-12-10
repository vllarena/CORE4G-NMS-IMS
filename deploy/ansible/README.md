# Despliegue automático con Ansible — Core 4G + NMS + IMS/VoLTE

Este directorio instala y configura una sede completa del stack en una máquina
Ubuntu limpia: sistema operativo, Docker, MongoDB, los 17 NFs de Open5GS, el
NMS (backend + frontend + nginx + Prometheus/Grafana + GenieACS), la
configuración de red del core (PLMN, direcciones, pools de UE, NAT), IMS/VoLTE
(Kamailio, PyHSS, MariaDB, Redis, RTPEngine, BIND) y los abonados de prueba.

**Ansible orquesta; no reimplementa el instalador.** La instalación del host la
sigue haciendo `backup-restore/bootstrap-fresh-host.sh` (idempotente, con los
workarounds ya probados: AVX/MongoDB, bloqueos de apt, Node 20, la trampa de
FRR). La configuración del core y de IMS se hace por la **API del NMS**
(`/api/auto-config/apply`, `/api/ims/install`, `/api/ims/configure`,
`/api/ims/sync-subscribers`). Ansible aporta inventario, variables por sede,
secretos, orden, idempotencia y verificación.

Basado en el diseño de [`docs/ansible-multisede.md`](../../docs/ansible-multisede.md).

---

## 1. Flujo del alumno — una sola máquina

En la máquina donde se quiere el core (Ubuntu 22.04/24.04, IP fija, acceso a
Internet):

```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/vllarena/CORE4G-NMS-IMS.git
cd CORE4G-NMS-IMS
sudo ./deploy/ansible/run-local.sh
```

Eso es todo. El script:

1. Instala `ansible-core` si no está (apt, o un venv privado como respaldo).
2. Detecta la IP principal de la máquina y la interfaz de salida (NAT).
3. Genera una contraseña de administrador y la guarda en `.env`.
4. Ejecuta el playbook completo.

Al terminar imprime la URL, el usuario (`admin`) y la contraseña:

```
NMS UI:    http://<IP>:8888/
User:      admin
Password:  <generada>
```

**Duración:** 40–60 minutos en un host limpio. La mayor parte es la
construcción de las imágenes Docker (~15–20 min) y la instalación de IMS
(~10–20 min). Volver a ejecutarlo es seguro y mucho más rápido: los pasos ya
aplicados se detectan y se saltan.

Requisitos: 8 GB de RAM recomendados, 4 vCPU, 30 GB de disco, IP fija y salida
a Internet (apt, npm, GitHub, Docker Hub). Si la CPU no tiene AVX, el
instalador usa MongoDB en Docker y compila Open5GS desde fuente
automáticamente.

### Variables útiles del flujo local

Se pasan como variables de entorno al script:

```bash
sudo CORE_IP=10.0.0.50 WAN_IF=ens18 ./deploy/ansible/run-local.sh
sudo FIRST_RUN_PASSWORD='MiClaveSegura' ./deploy/ansible/run-local.sh
sudo NMS_IMAGES_MODE=pull ./deploy/ansible/run-local.sh   # solo con registro
```

Cualquier argumento adicional se pasa a `ansible-playbook`, por ejemplo
`--check --diff` para una simulación o `-e nms_force_build=true` para forzar
la reconstrucción de imágenes.

---

## 2. Flujo de laboratorio — varias sedes por SSH

Preparado para las dos sedes de laboratorio (`192.168.168.253` y
`192.168.168.254`), cada una autocontenida.

En la máquina de control:

```bash
cd deploy/ansible
cp inventory/hosts.example.yml inventory/hosts.yml
$EDITOR inventory/hosts.yml
```

Cada host necesita:

- Acceso SSH por clave (`ansible_user`).
- `sudo` sin contraseña (o usar `--ask-become-pass`).
- La dirección de `core_ip` ya presente en una interfaz del host. Auto-Config
  **se niega** a escribir una dirección que el host no tiene.

Secretos con `ansible-vault`:

```bash
ansible-vault create playbooks/group_vars/all/vault.yml
# contenido:
# vault_nms_admin_password: "una-contraseña-larga"
```

Despliegue (una sede cada vez, `serial: 1`):

```bash
./run.sh -i inventory/hosts.yml --ask-vault-pass
```

Solo una sede, o solo comprobar:

```bash
./run.sh -i inventory/hosts.yml --ask-vault-pass --limit site-253
ansible-playbook -i inventory/hosts.yml playbooks/verify.yml --ask-vault-pass
```

### Construir en destino (`build`) o usar un registro (`pull`)

Por defecto cada sede construye sus imágenes localmente, sin registro. Si se
quiere construir una vez y reutilizar:

```yaml
# inventory/hosts.yml
nms_images_mode: pull
nms_registry: registry.example.org
nms_image_tag: "2026.12.10"
```

Las imágenes se publican con:

```bash
docker build -t registry.example.org/open5gs-nms-backend:2026.12.10 backend
docker build -t registry.example.org/open5gs-nms-frontend:2026.12.10 frontend
docker push registry.example.org/open5gs-nms-backend:2026.12.10
docker push registry.example.org/open5gs-nms-frontend:2026.12.10
```

`docker-compose.yml` ya declara
`image: ${NMS_BACKEND_IMAGE:-open5gs-nms-backend:local}` (y su equivalente de
frontend), de modo que `build` y `pull` etiquetan/consumen el mismo nombre.

---

## 3. Qué hace cada rol

| Rol | Qué hace |
|---|---|
| `base_os` | Comprueba Ubuntu 22/24, instala prerrequisitos del instalador, fija zona horaria, swap opcional. No duplica Docker/MongoDB/Open5GS: eso lo hace el script del repo. |
| `nms_deploy` | Clona el repo en la revisión pedida (o usa el checkout local), crea `.env` (clave a clave, sin duplicar la plantilla), instala el host y arranca el stack con `build`, `pull` o `none`. Espera a que el backend esté sano. |
| `nms_configure` | Login en la API. Aplica la configuración del core con Auto-Config (PLMN 4G/5G, S1-MME, NGAP, GTP-U, pools `internet`/`ims`, NAT, `ogstun`/`ogstun2`). Instala y configura IMS. |
| `subscribers` | Da de alta los abonados del fichero YAML de la sede (sin `pcc_rule` estáticas) y los sincroniza con PyHSS. |
| `verify` | Comprueba salud, 17 NFs activos, total de abonados, estado de IMS y resolución del dominio IMS. |

Los pasos largos son idempotentes mediante marcadores en
`/var/lib/open5gs-nms-ansible/`:

- `core-config.sha1`: sha1 del payload de Auto-Config aplicado.
- `ims-config.sha1`: sha1 de la configuración de IMS aplicada.

Si cambia una variable (por ejemplo el pool de UEs o la PLMN), el hash cambia y
ese paso se vuelve a aplicar; si no cambia, se salta. Para forzar IMS:

```bash
-e nms_force_ims_install=true
```

---

## 4. Variables principales

Están en [`playbooks/group_vars/all.yml`](playbooks/group_vars/all.yml) y en el
inventario por sede.

| Variable | Por defecto | Descripción |
|---|---|---|
| `core_ip` | — (obligatoria) | Dirección a la que se bindan los NFs e IMS. Debe existir en el host. |
| `wan_interface` / `nms_nat_interface` | detectada | Interfaz de salida para el NAT de las UE. |
| `nms_plmn_mcc` / `nms_plmn_mnc` | `001` / `01` | PLMN. Las dos sedes del laboratorio comparten PLMN porque ningún eNB ve ambos MME; si eso cambia, usa MNC distinto por sede. |
| `nms_tac` | `1` | Tracking Area Code. |
| `nms_internet_pool` / `_gateway` | `192.168.200.0/24` / `.1` | Pool del APN `internet` (`ogstun`). |
| `nms_ims_pool` / `_gateway` | `192.168.201.0/24` / `.1` | Pool del APN `ims` (`ogstun2`). |
| `nms_rtp_port_min` / `_max` | `20000` / `30000` | Rango RTP de RTPEngine. |
| `nms_images_mode` | `build` | `build`, `pull` o `none`. |
| `nms_repo_version` | `main` | Commit/tag a desplegar (fijarlo para reproducibilidad). |
| `nms_admin_password` | — | Contraseña inicial. Vacía = usar `vault_nms_admin_password`. |
| `nms_configure_core` | `true` | Aplicar Auto-Config. `false` en hosts ya configurados a mano. |
| `nms_configure_ims` | `true` | Instalar/configurar IMS. |
| `nms_manage_subscribers` | `true` | Alta y sincronización de abonados. |

Abonados: `files/<site_id>/subscribers.yml`. Cada entrada lleva
`imsi, msisdn, k, opc, amf, internet_ip, ims_ip`. El alta es idempotente por
IMSI: si ya existe, no se toca.

---

## 5. Comprobaciones posteriores

```bash
curl -s http://127.0.0.1:8888/api/health
systemctl is-active open5gs-{nrf,scp,amf,smf,upf,ausf,udm,udr,pcf,nssf,bsf,mme,hss,pcrf,sgwc,sgwu,sepp}d
getent hosts ims.mnc001.mcc001.3gppnetwork.org
curl -s -b cookies -c cookies -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"..."}' http://127.0.0.1:8888/api/auth/login
curl -s -b cookies http://127.0.0.1:8888/api/ims/status | jq '{installed,imsEnabled,imsSubscribers,smfImsConfigured,dnsConfigured}'
```

El rol `verify` automatiza todo lo anterior y falla con un mensaje concreto
(qué NF está caído, cuántos abonados hay, si IMS está habilitado).

---

## 6. Problemas conocidos y decisiones deliberadas

- **Reiniciar `kamailio-pcscf` borra las SA IPsec de todos los UEs
  registrados.** Volver a ejecutar el playbook no reinicia P-CSCF salvo que
  cambie la configuración de IMS (hash distinto). Aun así, tras cambiar algo de
  IMS, los móviles deben re-registrarse (modo avión o reinicio).
- **PLMN compartida:** las dos sedes usan `001/01` por diseño. Es seguro
  mientras cada eNB/gNB vea un solo MME/AMF. Si compartes RAN entre sedes,
  cambia `nms_plmn_mnc` en una de ellas.
- **No se restauran backups completos entre sedes.** Arrastran IPs, PLMN,
  abonados y certificados de la sede original. Este kit construye desde cero.
- **Sin `pcc_rule` estáticas.** Un bearer QCI=1 declarado en el abonado hace
  que los eNB reales rechacen el attach (`E_RABFailedToSetupList`). La voz crea
  el bearer dedicado por Rx cuando el P-CSCF lo autoriza.
- **`ENABLE_IMS_MODULE=true`** se escribe en `.env`. Es un flag de build del
  frontend, así que un cambio en él exige reconstruir la imagen del frontend.
- **La configuración de radios (TG200, Mikrotik, eNB/gNB) queda fuera de
  alcance**; este kit deja el core, el NMS e IMS listos para que los equipos se
  conecten.
- **El primer arranque puede tardar** en mostrar la UI mientras Docker
  construye; el rol espera explícitamente a `/api/health`.

---

## 7. Estructura

```text
deploy/ansible/
├── ansible.cfg
├── requirements.yml            # opcional; el kit solo usa ansible.builtin
├── run-local.sh                # flujo alumno (una máquina)
├── run.sh                      # flujo laboratorio (SSH, varias sedes)
├── inventory/
│   ├── local.yml
│   └── hosts.example.yml
├── files/
│   ├── local/subscribers.yml
│   ├── site-253/subscribers.yml
│   └── site-254/subscribers.yml
├── playbooks/
│   ├── site.yml                # despliegue completo
│   ├── verify.yml              # solo comprobaciones
│   └── group_vars/
│       ├── all.yml
│       └── all/vault.yml.example
└── roles/
    ├── base_os/
    ├── nms_deploy/
    ├── nms_configure/
    ├── subscribers/
    └── verify/
```
