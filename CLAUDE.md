# FotoSSD — guía para Claude Code

App iOS personal (SwiftUI) que copia fotos originales de la fototeca del iPhone (+ el video de las Live Photos) a un SSD externo USB-C, por álbumes, con jobs encolados, verificación SHA-256 y reanudación segura. **Lenta pero confiable.**

- Especificación completa (fuente de verdad del diseño): [docs/SPEC-fotossd.md](docs/SPEC-fotossd.md)
- Instalación y prueba sin pagar: [docs/GUIA-app-iphone-sin-pagar.md](docs/GUIA-app-iphone-sin-pagar.md)
- Detalles personales del entorno de pruebas: `CLAUDE.local.md` y `.env` (gitignored; **nunca** copiarlos a archivos versionados).

## Datos fijos
- Nombre: **FotoSSD**. Bundle ID: **`cl.fotossd.app`** — fijo, **no cambiarlo nunca**. Tarea iOS 26: `cl.fotossd.app.copyqueue` (construirla en runtime desde `Bundle.main.bundleIdentifier`).
- iOS mínimo **18.0**, solo iPhone. Swift 6 toolchain con **modo de lenguaje Swift 5 + strict concurrency `targeted`**.
- Dependencia: GRDB 7.x (SPM). Tests con Swift Testing.
- Repo **público**: no commitear datos personales, Apple IDs, UDIDs, ni nada de `.env`.

## Reglas de trabajo
- Las decisiones de diseño de la spec ya están tomadas: **respetarlas**.
- Ante cualquier decisión de diseño que no esté en la spec: **preguntar al usuario antes de implementar. No asumir.**
- Lo marcado **[VERIFICAR]** en la spec se confirma en la documentación de Apple antes de usarlo.
- **UI en español**; identificadores y comentarios del código **en inglés**.
- **No commitear `.xcodeproj`**: se genera con XcodeGen desde `project.yml`.
- Avanzar hito a hito (spec §17). No empezar el siguiente hasta que el usuario confirme en su iPhone.

## Entorno y ciclo de build (restricciones duras)
- El usuario trabaja en **Windows, sin Mac ni Xcode**: no se puede compilar ni ejecutar localmente.
- Única vía de compilar y testear: **GitHub Actions** (`macos-26`, workflow `build-ipa` en `.github/workflows/build.yml`). Corre en push a `main`, tags `v*`, PR y manual.
  - Lanzar: `gh workflow run build-ipa --ref main` · seguir: `gh run watch <id>` · errores: `gh run view <id> --log-failed` · artefacto: `gh run download <id>`.
- Revisar el código con cuidado antes de cada push y agrupar cambios: cada ida y vuelta a CI cuesta minutos.
- Simulador de CI: **iPhone 17 Pro** (la imagen `macos-26` no trae "iPhone 16 Pro"). Comprobar con `xcrun simctl list devices available` si cambia la imagen.
- El `.ipa` sale **sin firmar**; el usuario lo firma e instala con Sideloadly y un Apple ID gratis (perfil de 7 días, sin capabilities de pago, sin extensiones).
- Sin depurador: el diagnóstico en el dispositivo depende del logging propio de la app (spec §14).

## Estructura
```
project.yml                 XcodeGen (versión inyectable: CURRENT_PROJECT_VERSION=github.run_number)
FotoSSD/App                 entrada de la app, RootView (TabView), AppInfo
FotoSSD/Features/{Albums,Queue,More,Destination}
FotoSSD/Core/{Photos,Destination,Manifest,Engine,Execution,Persistence,Notifications,Logging}
FotoSSD/Theme               tokens (valores del sistema hasta que llegue la base CSS)
FotoSSD/Resources/Info.plist
FotoSSDTests/
docs/
```
Las carpetas vacías llevan `.gitkeep` (excluido de las fuentes en `project.yml`).

## Estado de los hitos
- **M0** (app mínima + CI + `.ipa` + instalación con Sideloadly): **cerrado**. Build 2 instalado con Sideloadly y confirmado en el iPhone (modo "solo app abierta", SQLite 3.43.2).
  - Windows: iTunes e iCloud deben ser los instaladores **web** de apple.com (no Microsoft Store, ni la app "Dispositivos Apple"); los enlaces están en sideloadly.io.
- **M1** (destino en SSD: carpeta, bookmark, prueba de escritura, `volume.json`, pantalla de destino): **cerrado**. Build 3 confirmado en el iPhone con SSD exFAT; `volume.json` verificado en Windows.
  - Lección: iOS en exFAT guarda un espacio final del nombre como **U+F028** (carácter privado, mapeo de Apple para caracteres que Windows no acepta). Windows lo muestra pero no se puede abrir por ruta escrita a mano. La sanitización de §5.1 (quitar espacios/puntos finales) es imprescindible.
- Los `.ipa` descargados de CI se guardan en `build/` (ignorada por git).
- **M2** (permiso de Fotos, lista de álbumes, copia de prueba de una foto con streaming, hash, verificación y rename): **cerrado**. Build 5 confirmado en el iPhone con el SSD: la Live Photo quedó como `prueba_ a_b_/2026-12-01_181314_9c1caaeadca8.HEIC` + `.MOV` y se abrió en Windows (la carpeta sanitizada se abre por ruta escrita a mano).
  - `presentLimitedLibraryPicker` está en **PhotosUI** (`import PhotosUI`), no en Photos.
  - PhotoKit verificado en la documentación de Apple: `PHAssetResource.originalFilename` está deprecado en iOS 27 (su reemplazo `filename` solo existe desde iOS 27), así que con iOS 18 mínimo se sigue usando `originalFilename`.
- **M3** (pipeline completo + GRDB + manifiesto + reconciliación + reintentos): implementado, **pendiente de confirmar en el iPhone** con el SSD.
  - Si un run de CI se cancela con "job was not acquired by Runner" es falta de capacidad de macOS: `gh run rerun <id>`.
- M4–M6: ver spec §17.

## Decisiones tomadas con el usuario fuera de la spec
- **M1**: el bookmark va en GRDB desde M1 (`DatabaseMigrator`, tabla `destination` + columna `is_active`; un índice único parcial garantiza un solo destino activo; los destinos anteriores se conservan inactivos).
- **M1**: el logger de archivo (spec §14) se adelantó a M1, sin visor (el visor y Compartir quedan para M6).
- **M1**: `TabView` completo desde M1 (Álbumes con la tarjeta de destino, Cola provisional, Más → Destino y Acerca de).
- **M1**: se **rechazan** las carpetas que no estén en un disco externo: mismo `volumeIdentifier` que el contenedor de la app ⇒ interno. Si iOS no da el dato (o es incoherente), se acepta y se registra un warning.
- **M1**: `volume.json` dañado o con `formatVersion` > 1 ⇒ error y **no se toca**. Al recomprobar un destino guardado no se escribe nada; si falta `volume.json` o el id no coincide ⇒ "elegir carpeta de nuevo".
- **M1**: la conexión del SSD se comprueba al abrir la app, al volver a primer plano y con "Comprobar de nuevo" (el sondeo cada 2–3 s es solo para jobs en pausa, M4).
- **M1**: el aviso "no es exFAT" solo se muestra si el tipo se identifica con certeza (`volumeTypeNameKey`, iOS 16.4+, verificado); si iOS no lo reconoce, se muestra "No se pudo determinar" sin aviso.

- **M2**: zona horaria del nombre de archivo = la **del dispositivo** (§19.4). RAW+JPEG: se copia solo `.photo` y el `.alternatePhoto` se **ignora con un warning** (§19.5).
- **M2**: la Live Photo (`.pairedVideo`) entra ya en M2. Se copia el video si existe el recurso `.pairedVideo`; si `photoLive` y el recurso no coinciden, se registra un warning.
- **M2**: lista de álbumes con búsqueda por nombre, **sin** el botón "Agregar a la cola" (llega en M4). Orden: Recientes, luego los demás inteligentes, luego los del usuario (por título). Se excluyen los vacíos, "Ocultas" y los compartidos de iCloud (`albumCloudShared`, `albumMyPhotoStream`).
- **M2**: el permiso de Fotos se pide desde una pantalla con el botón "Permitir acceso a Fotos" (no automático). Denegado o restringido ⇒ mensaje + "Abrir Ajustes". Limitado ⇒ aviso con "Elegir más fotos" (`presentLimitedLibraryPicker`) y "Abrir Ajustes"; `PHPhotoLibraryPreventAutomaticLimitedAccessAlert = YES`.
- **M2**: copia de prueba desde el detalle del álbum ("Copiar 1 foto de prueba"): copia la foto **más reciente** del álbum a la carpeta del álbum (§5.1) y la registra ya en `.fotossd/albums.csv` (mismas convenciones que `manifest.csv`: BOM, RFC 4180, CRLF, append-only, línea final incompleta recortada antes de añadir). Sin manifiesto ni base de datos hasta M3.
- **M2**: una carpeta del SSD con el nombre del álbum que **no** esté en `albums.csv` (creada por el usuario) cuenta como ocupada ⇒ ` (2)`. La comparación de nombres ignora mayúsculas y normalización Unicode (exFAT/Windows). `albums.csv` con encabezado o filas inválidas ⇒ error y **no se toca**.

- **M3**: la copia se lanza con **«Copiar álbum»** en el detalle del álbum; la copia de prueba de M2 se eliminó. Un job corre a la vez; puede haber varios en pausa (los de otro destino quedan guardados y ocultos).
- **M3**: el detalle muestra el progreso (n/total, copiadas/saltadas/fallidas, archivo, MB escritos, MB/s) con **«Detener»** (pausa `user`) y **«Continuar»** (mismo job e instantánea). Sin «Cancelar» hasta M4. La pestaña Cola tiene una tarjeta mínima (en curso y en pausa) que lleva al álbum.
- **M3**: error de entorno ⇒ job `paused(destination_missing | disk_full | photos_permission)` sin gastar intentos, con motivo y acción; «Continuar» solo con el SSD accesible. Sin sondeo automático (llega en M4).
- **M3**: §9.2 completo sin notificación: pantalla encendida mientras corre (siempre; el ajuste llega después) y, al pasar a segundo plano, `beginBackgroundTask` → parar en punto seguro → `paused(app_backgrounded)`.
- **M3**: motivo de pausa nuevo **`interrupted`**: al arrancar, un job que quedó `running` (app cerrada o matada) pasa a `paused(interrupted)`.
- **M3**: `creation_date` y `copied_at` del manifiesto en ISO 8601 con segundos y el **offset del dispositivo** (`2024-03-15T14:22:33-03:00`); sin fecha ⇒ vacío. `job_item.creation_date` usa el mismo formato.
- **M3**: paso 1 = solo el margen de **200 MB** libres (sin estimar el tamaño del recurso); ENOSPC durante la escritura ⇒ `disk_full`.
- **M3**: reintentos = intento inicial + **3 reintentos** tras 1 s, 3 s y 9 s (4 intentos). Fallan al tiro, sin reintentos: sin original, original solo en iCloud y foto borrada de Fotos después de la instantánea. Antes de culpar al elemento se comprueba el entorno (permiso de Fotos, SSD con el mismo `volume.json`).
- **M3**: «X de Y ya en este SSD» solo en el detalle del álbum (la lista y «Volver a escanear manifiestos» quedan para M4). Al terminar, el detalle muestra la última copia, la lista de fallidas con su error y «Reintentar fallidos» (job nuevo con `retry_of_job_id`).
- **M3**: los tests de inyección de fallos de §7.2 entran en M3 (`FaultHook`, nil en producción). `manifest.csv` con encabezado o filas inválidas ⇒ error y **no se toca** (misma regla que `albums.csv`).

## Decisiones pendientes (spec §19)
Reordenar la cola, base CSS. Preguntar antes del hito que las necesite.
