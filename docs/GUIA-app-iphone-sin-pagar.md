# Cómo tener tu app en el iPhone sin pagar (desde Windows)

*Guía personal para el prototipo FotoSSD. Revisada el 1 de diciembre de 2026.*

---

## 1. Respuesta corta

**Sí, puedes tener la app en tu iPhone sin pagar nada,** con tres condiciones:

1. **La app deja de abrir a los 7 días** y hay que reinstalarla encima (unos minutos, con el iPhone conectado al PC o por Wi-Fi). **Si la instalas encima sin borrarla, no pierdes datos.**
2. **Máximo 3 apps** tuyas instaladas así al mismo tiempo.
3. Como **no tienes Mac**, la firma no la hace Xcode. Se hace con una **herramienta de terceros en Windows** (recomendada: Sideloadly) usando tu Apple ID.

GitHub Actions **compila** la app gratis, pero **no puede firmarla** con una cuenta gratuita. Por eso el flujo es:

```
Código en GitHub ──► GitHub Actions (macOS + Xcode 26) ──► FotoSSD-unsigned.ipa
                                                               │ (lo descargas)
                                                               ▼
                                   Windows: Sideloadly firma con tu Apple ID
                                                               │ (cable USB o Wi-Fi)
                                                               ▼
                                         iPhone (Modo desarrollador activo)
```

---

## 2. Qué cuentas necesitas

| Cuenta | Costo | Para qué |
|---|---|---|
| **Apple ID** (la que ya tienes, u otra creada solo para esto) | Gratis | Firmar la app ("Personal Team"). Conviene entrar una vez a developer.apple.com y aceptar el acuerdo de desarrollador gratuito |
| **GitHub** | Gratis | Repo + Actions para compilar |
| Apple Developer Program | **99 USD/año** (opcional) | Solo si más adelante quieres evitar la reinstalación semanal (ver §8) |

**¿Apple ID principal o secundario?** Sideloadly te pide tu Apple ID y tu contraseña para pedirle a Apple el certificado gratuito. Es una herramienta de terceros y de código cerrado. Mucha gente usa un **Apple ID secundario** solo para firmar. Funciona igual: la app firmada con otro Apple ID **sí puede leer tu fototeca**, porque el permiso de Fotos se da en el iPhone y no depende de la cuenta que firmó. Si usas uno secundario, inicia sesión con él **solo en Sideloadly**, no en el iPhone.

---

## 3. Límites de la cuenta gratuita (oficiales de Apple)

- Perfiles de instalación válidos **7 días**.
- Hasta **3 apps** propias instaladas por dispositivo.
- Hasta **10 App IDs** (identificadores de app) cada 7 días y **3 dispositivos** registrados. Para ti no es problema: una app, un iPhone.
- Sin TestFlight, sin App Store y sin *capabilities* de pago (iCloud, push, App Groups…). **La app está diseñada para no necesitar ninguna.**

---

## 4. ¿Por qué GitHub Actions no puede firmar gratis?

Con una cuenta gratuita, los certificados y perfiles **solo los genera Xcode** (o una herramienta que imita lo que hace Xcode) con el iPhone conectado. Las cuentas gratuitas **no tienen acceso al portal de certificados** ni a la API de App Store Connect, que es lo que usan los pipelines de CI para firmar solos. Por eso:

- **Actions compila** (tiene Macs con Xcode 26: la imagen `macos-26`).
- **La firma ocurre en tu PC**, en el momento de instalar.

Con la cuenta de pago sí se puede automatizar la firma en Actions (ver §8).

---

## 5. Costo de GitHub Actions

- **Repo público:** los runners estándar (incluido macOS) son **gratis y sin límite** para repos públicos. Tu código quedaría visible. No hay secretos en este proyecto, así que no es un problema técnico, solo de preferencia.
- **Repo privado:** el plan Free incluye una cuota mensual, que desde fines de octubre de 2026 se cuenta **en dólares** (12 USD/mes en GitHub Free). macOS cuesta alrededor de 0,05–0,06 USD por minuto, así que la cuota alcanza para unos **200 minutos de macOS al mes**. Un build con tests tarda unos 5–10 minutos, lo que da para **20–35 builds al mes**. Suficiente si no compilas en cada push. El workflow de la especificación ya está configurado así: manual, por tag o en PR.

**Decisión pendiente tuya:** repo público (sin preocuparte por minutos) o privado (cuidando cuántos builds lanzas).

---

## 6. Instalación paso a paso (Windows)

### 6.1 Preparación (una sola vez)
1. **Windows:** desinstala iTunes e iCloud si los tienes **desde Microsoft Store**. Instala las versiones **descargadas directamente del sitio de Apple**: Sideloadly no funciona con las de la Store.
2. Instala **Sideloadly** desde su sitio oficial (sideloadly.io).
3. **iPhone:** conéctalo al PC, desbloquéalo y toca **"Confiar en este ordenador"**.
4. **Modo desarrollador** (obligatorio desde iOS 16): *Ajustes → Privacidad y seguridad → Modo desarrollador → activar → reiniciar → confirmar*. Si no aparece la opción, aparece después del primer intento de instalación.
5. **Hardware:**
   - **Cable USB-C de datos USB 3 (10 Gb/s)**: el de la caja del iPhone es USB 2.
   - **SSD formateado en exFAT, con una sola partición.** Es el formato que leen bien tanto el iPhone como Windows. Al formatear en Windows, usa un tamaño de unidad de asignación de 128 KB a 1024 KB. (APFS y HFS+ también funcionan en el iPhone, pero Windows no los lee sin software extra. NTFS no sirve.)

### 6.2 Compilar
1. En GitHub: *Actions → build-ipa → Run workflow* (o crea un tag `v0.1.0`).
2. Cuando termine, descarga el artefacto `FotoSSD-ipa-<n>` (un `.zip` que contiene el `.ipa`).

### 6.3 Instalar
1. Abre Sideloadly, con el iPhone conectado y desbloqueado.
2. Arrastra el `.ipa`, escribe tu Apple ID y pulsa **Start**. Si tienes verificación en dos pasos, te pedirá el código de 6 dígitos.
3. **No cambies el bundle ID** en las opciones avanzadas: la app usa ese identificador para la tarea en segundo plano de iOS 26.
4. En el iPhone: *Ajustes → General → VPN y gestión de dispositivos →* tu Apple ID *→ Confiar*.
5. Abre FotoSSD. En *Más → Acerca de* verás el número de build, para saber qué versión tienes.

### 6.4 Cada 7 días (o al actualizar la app)
- Repite §6.3 con el `.ipa` (el mismo o uno nuevo). **No borres la app antes:** si la instalas encima, conservas la cola, los ajustes y la carpeta del SSD recordada.
- **Refresco por Wi-Fi:** en iTunes, con el iPhone conectado: *Resumen → Opciones → "Sincronizar con este dispositivo vía Wi-Fi"*. Así Sideloadly puede refrescar sin cable, si el PC está encendido y en la misma red.
- Aunque se te pase la fecha y la app no abra, **no pasa nada con tus fotos ni con el SSD**: reinstalas y sigues. El SSD es la fuente de verdad.

### 6.5 Alternativa: SideStore (refresco desde el propio iPhone)
SideStore te deja refrescar la firma **desde el iPhone**, sin PC cada semana. La instalación inicial es más compleja: se hace con **iloader** (código abierto, MIT) desde el PC y requiere configurar un "pairing file". Vale la pena si la reinstalación semanal te molesta y no quieres pagar. Para el prototipo, empieza con Sideloadly.

---

## 7. Sobre tu iOS 18 y el segundo plano

- La app funciona en **iOS 18**, pero **solo copia con la app abierta**: mantiene la pantalla encendida y, si sales, pausa de forma limpia y te avisa.
- En **iOS 26** existe una API (`BGContinuedProcessingTask`) que deja que una copia iniciada por ti siga **al salir de la app**, con una barra de progreso del sistema. Aun así, iOS puede cortarla si le faltan recursos. La app la usa automáticamente si detecta iOS 26.
- **Plan sugerido:** usa FotoSSD para pasar fotos al SSD, verifica los archivos en Windows, borra **tú** desde Fotos lo que ya está respaldado (luego vacía "Eliminado recientemente") y así liberas espacio para actualizar a iOS 26.
- Actualizar iOS **no** desinstala la app. El Modo desarrollador se mantiene.

---

## 8. ¿Cuándo valdría la pena pagar 99 USD/año?

| | Gratis | De pago |
|---|---|---|
| Duración de la firma | 7 días | 1 año |
| Firma automática en GitHub Actions | ❌ | ✅ (certificado + perfil como *secrets*) |
| TestFlight / instalar por enlace | ❌ | ✅ |
| Necesitas PC/Sideloadly para instalar | Sí | No (TestFlight) |
| Capabilities extra (iCloud, App Groups…) | ❌ | ✅ |

Para un prototipo personal **lo gratis basta**. Paga solo si la reinstalación semanal se vuelve una molestia real.

---

## 9. Riesgos y precauciones

- **Herramientas de terceros:** Sideloadly, SideStore e iloader no son de Apple. Descárgalas solo de sus sitios o repositorios oficiales. Considera usar un Apple ID secundario (§2).
- **La app solo lee tu fototeca;** nunca borra ni modifica nada. Aun así, **no borres fotos del iPhone hasta comprobar en Windows** que los archivos del SSD se abren bien.
- **Desconectar el SSD en mitad de una copia** no deja archivos corruptos con nombre final: la app escribe a un temporal, verifica y luego renombra. Igual conviene pausar antes de desconectar.
- **exFAT no tiene journaling:** en Windows, usa "Quitar hardware de forma segura" antes de desconectar el disco.

---

## 10. Checklist "¿puedo tenerla corriendo pronto?" (Hito M0)

Antes de que Claude Code escriba funcionalidad, valida toda la cadena con una app vacía:

- [ ] Repo en GitHub creado (público o privado: tu decisión).
- [ ] El workflow `build-ipa` corre en `macos-26` y produce un `.ipa`.
- [ ] iTunes e iCloud (versión web de Apple) + Sideloadly instalados en Windows.
- [ ] Modo desarrollador activo en el iPhone.
- [ ] `.ipa` instalado con Sideloadly y perfil marcado como de confianza.
- [ ] La app "hola mundo" abre y muestra el número de build.

Si todo esto funciona, el resto es solo código: el camino gratuito queda validado.

---

## 11. Flujo de trabajo con Claude Code (Windows)

Claude Code **no puede compilar en tu PC**: no hay Xcode en Windows. Cada cambio se valida así:

```
Claude Code edita → git push → GitHub Actions compila y testea → (Code lee los logs con gh)
      ↑                                                                   │
      └──── tú reportas resultado ← pruebas en el iPhone ← Sideloadly ← descargas el .ipa
```

### 11.1 Antes de abrir Claude Code
1. **Decide:** nombre de la app, bundle ID (ej. `cl.tunombre.fotossd`, **no lo cambies después**) y repo público o privado (§5).
2. **Instala en Windows:**
   - **Git for Windows** (git-scm.com). Así Claude Code puede usar Bash.
   - **GitHub CLI:** `winget install GitHub.cli`, luego `gh auth login`. Con esto Claude Code puede lanzar el workflow, leer logs y descargar el `.ipa`.
   - **Claude Code**, en PowerShell: `irm https://claude.ai/install.ps1 | iex`. Después, `claude --version`. Requiere un plan de pago de Claude (Pro o superior).
3. **Crea el repo:** `gh repo create fotossd --private --clone` (o `--public`), luego `cd fotossd`. Copia los dos `.md` a `docs/` y haz un commit inicial.
4. Abre `claude` dentro de la carpeta y pega el prompt de inicio.

### 11.2 Mientras Claude Code trabaja (en paralelo)
- Prepara §6.1: iTunes e iCloud (versión web de Apple), Sideloadly, y elige el Apple ID para firmar.
- Si el antivirus bloquea Sideloadly, añade una excepción solo para su instalador oficial.
- Para el hito M1 y siguientes vas a necesitar **el SSD en exFAT** y **el cable USB 3**. Tenlos listos.

### 11.3 Ciclo de prueba de cada hito
1. Claude Code te avisa que el build está en verde y en qué run.
2. Descarga el `.ipa` (`gh run download <id>` o desde la pestaña Actions) e instálalo con Sideloadly **encima** de la versión anterior.
3. Prueba lo que te indique Code y verifica el **número de build** en la app.
4. Repórtale el resultado, con capturas, los mensajes de error de Sideloadly o el archivo de log (*Archivos → En mi iPhone → FotoSSD → logs*, desde M1).

---

## Glosario

- **IPA:** el paquete instalable de una app de iOS (un zip con la carpeta `Payload/App.app`).
- **Firmar:** sellar la app con un certificado de Apple para que el iPhone acepte ejecutarla.
- **Perfil de aprovisionamiento:** el permiso que dice "esta app, firmada por esta cuenta, puede correr en este iPhone hasta esta fecha".
- **Personal Team:** el nombre que usa Xcode para tu cuenta Apple gratuita de desarrollo.
- **Sideload:** instalar una app fuera de la App Store.
- **Runner:** la máquina virtual de GitHub Actions que ejecuta el build (aquí, un Mac con macOS 26 y Xcode 26).
