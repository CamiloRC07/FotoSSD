# FotoSSD — Especificación del prototipo (para Claude Code)

> **Nombre:** FotoSSD. **Bundle ID:** `cl.fotossd.app` (fijo, no cambiarlo nunca). Ver §19.
>
> **Regla para Claude Code:** todas las decisiones de diseño de este documento ya las tomó el usuario. **Ante cualquier decisión de diseño que no esté cubierta aquí, pregunta al usuario antes de implementar.** Los detalles técnicos marcados con **[VERIFICAR]** deben confirmarse contra la documentación de Apple antes de darlos por buenos.

---

## 1. Objetivo

App iOS de uso personal que copia fotos de la fototeca del iPhone a un SSD externo conectado por USB-C. Debe funcionar con fototecas del orden de **10.000 elementos**, procesando por *jobs* encolados, de forma **lenta pero confiable**: ningún archivo puede quedar corrupto o a medias con su nombre final, todo debe ser reanudable tras cualquier interrupción (app cerrada, iOS mata la app, cable desconectado, disco lleno) y una nueva ejecución nunca debe duplicar trabajo ya hecho.

### No-objetivos del prototipo
- Copiar videos normales (solo fotos y el video emparejado de las Live Photos).
- Copiar versiones editadas (solo originales).
- Descargar originales desde iCloud (el usuario no usa Fotos de iCloud).
- Borrar o modificar nada en la fototeca. **La app nunca escribe en Fotos.**
- Restaurar del SSD al iPhone, galería de miniaturas del SSD, sincronizar varios iPhones.
- UI pulida: se busca algo funcional con buena UX. El usuario entregará una base CSS para el estilo (ver §14.3).

---

## 2. Decisiones tomadas (resumen)

| Tema | Decisión |
|---|---|
| Stack | **SwiftUI nativo** |
| Build | **Sin Mac.** Proyecto generado con **XcodeGen**; compilación en **GitHub Actions (`macos-26`)**; salida `.ipa` **sin firmar** |
| Instalación | El usuario firma e instala desde **Windows** con su Apple ID gratis (Sideloadly u otra herramienta). Ver la guía aparte |
| iPhone objetivo | iPhone con USB-C a velocidad USB 3. Hoy **iOS 18**; podría actualizar a 26 |
| Versión mínima | **iOS 18.0**. Si el dispositivo tiene iOS 26 o superior, usar `BGContinuedProcessingTask`; si no, modo "app abierta" |
| Selección | **Por álbum** (álbumes del usuario y álbumes inteligentes; "Recientes" = toda la fototeca) |
| Contenido | **Foto original tal cual** (HEIC/JPG/DNG…) + **video emparejado de Live Photo** |
| iCloud | No aplica. `isNetworkAccessAllowed = false`; si un recurso no está local, el elemento falla con un error claro |
| Originales en iPhone | **Nunca borrar** |
| Estructura en el SSD | Carpeta por **álbum**; archivo `AAAA-MM-DD_HHmmss_<hash12>.<ext>` |
| Live Photo | El video usa **el mismo nombre base** que su foto, con su extensión (`.MOV`) |
| Foto en varios álbumes | **Se copia igual** en cada carpeta de álbum (cada carpeta es autosuficiente) |
| Verificación | **Releer desde el SSD y comparar SHA-256** (lectura sin caché) |
| Metadatos en el SSD | **`manifest.csv` por álbum** (más una carpeta interna `.fotossd/` para el funcionamiento, ver §5) |
| Concurrencia | **Secuencial**, un archivo a la vez |
| Errores | **Reintentar 3 veces, marcar como fallido y seguir.** Al final: "Reintentar fallidos" |
| Fuente de verdad | **El SSD manda** (`manifest.csv` + archivos). La base de datos de la app es un journal o caché reconstruible |
| Persistencia en la app | **SQLite con GRDB** |
| Jobs | **Cola** de jobs (un álbum = un job) que se ejecutan secuencialmente |
| Notificaciones | **Sí**, locales: job terminado, terminado con fallidos, en pausa (si la app no está activa) |
| Idioma | **UI en español; identificadores y comentarios del código en inglés** |

---

## 3. Restricciones de plataforma (importantes)

1. **Firma con cuenta gratis (Personal Team):** no se pueden usar *capabilities* que requieran el programa de pago (App Groups, iCloud, Push, etc.). **No hay entitlements especiales.** No se crean **extensiones** (widgets, Live Activities propias, share extensions): complican la firma con sideload y consumen App IDs (límite de 10 cada 7 días).
2. **La app caduca cada 7 días** y el usuario la reinstala encima. Los datos de la app (SQLite, ajustes, bookmark) sobreviven si reinstala sin borrar. Si se pierden, el SSD tiene la verdad (§8).
3. **Sin Mac ni depurador:** la app debe tener **logging propio**, visible y exportable desde la propia app (§15).
4. **Segundo plano:** iOS 18 no permite trabajos largos en segundo plano. iOS 26 añade `BGContinuedProcessingTask`, que el sistema puede cortar en cualquier momento. Por eso el pipeline debe ser seguro ante una interrupción en cualquier punto (§7).
5. **Formato del SSD:** iOS escribe en APFS, exFAT, HFS+ y FAT32, con una sola partición. **El usuario usa Windows, así que el formato recomendado es exFAT.** exFAT no tiene journaling: desconectar el disco en mitad de una escritura puede dejar basura, y por eso existen el `.tmp`, el `F_FULLFSYNC` y la verificación.

---

## 4. Stack técnico

- **Swift 6 toolchain** (Xcode 26.x en CI). Modo de lenguaje propuesto: **Swift 5 con strict concurrency `targeted`** para no pelear con los callbacks de PhotoKit en un prototipo. *(Propuesta: confirmar con el usuario si prefiere Swift 6 estricto.)*
- **SwiftUI** con navegación por `TabView` + `NavigationStack`.
- **PhotoKit** (`Photos`): `PHPhotoLibrary`, `PHAssetCollection`, `PHAsset`, `PHAssetResource`, `PHAssetResourceManager`.
- **CryptoKit**: `SHA256` incremental.
- **GRDB.swift** (Swift Package, versión estable más reciente, major 7.x) con WAL.
- **BackgroundTasks**: `BGTaskScheduler`, `BGContinuedProcessingTaskRequest` (solo `#available(iOS 26, *)`).
- **UserNotifications**: notificaciones locales.
- **UniformTypeIdentifiers** + `UIDocumentPickerViewController` (envuelto en `UIViewControllerRepresentable`) para elegir la carpeta.
- **os.Logger** + logger de archivo propio.
- **XcodeGen** (`project.yml`) como única fuente del proyecto. **No commitear `.xcodeproj`.**
- **Tests:** XCTest o Swift Testing; deben correr en el simulador en CI.

---

## 5. Estructura en el SSD

El usuario elige una **carpeta raíz** en el SSD (puede ser la raíz del disco o una subcarpeta). Todo vive dentro:

```
<raíz elegida>/
├── .fotossd/                       # interno de la app (oculto)
│   ├── volume.json                 # {"id": "<uuid>", "createdAt": "<iso8601>", "formatVersion": 1}
│   ├── albums.csv                  # album_local_id, folder_name, album_title, created_at
│   └── tmp/                        # archivos en escritura (*.tmp); se vacía al reconciliar
├── Vacaciones 2024/
│   ├── manifest.csv
│   ├── 2024-03-15_142233_9f86d081884c.HEIC
│   ├── 2024-03-15_142233_9f86d081884c.MOV   # video de la Live Photo (mismo nombre base)
│   └── 2024-03-15_142410_a41c0e77b2d9.JPG
└── Recientes/
    └── …
```

### 5.1 Nombre de carpeta de álbum
- Se parte del título del álbum. Se sanitiza para exFAT **y Windows**:
  - reemplazar `/ \ : * ? " < > |` y los caracteres de control por `_`;
  - quitar puntos y espacios al final;
  - evitar nombres reservados de Windows (`CON`, `PRN`, `AUX`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9`) añadiendo `_`;
  - limitar a unos 100 caracteres.
- Si dos álbumes distintos dan el mismo nombre, sufijo ` (2)`, ` (3)`…
- La asociación álbum → carpeta se guarda en `.fotossd/albums.csv`, con clave `album_local_id`. **Si el álbum se renombra en Fotos, se sigue usando la carpeta original.**

### 5.2 Nombre de archivo
`<fecha>_<hash12>.<ext>`

- `<fecha>` = `creationDate` del `PHAsset` en la **zona horaria actual del dispositivo**, formato `yyyy-MM-dd_HHmmss` (locale `en_US_POSIX`). Si no hay fecha: `sin-fecha`.
- `<hash12>` = primeros 12 caracteres hex (minúsculas) del **SHA-256 del recurso foto original**.
- `<ext>` = extensión del `originalFilename` del recurso, **conservando mayúsculas o minúsculas** (`.HEIC`, `.JPG`, `.DNG`…).
- Video de Live Photo: **mismo `<fecha>_<hash12>` de la foto** + extensión del recurso de video (normalmente `.MOV`).
- Colisión de nombre con **contenido distinto** (prácticamente imposible): añadir `_2`, `_3`… y registrarlo en el log como warning.

### 5.3 `manifest.csv` (uno por carpeta de álbum)
- UTF-8 **con BOM** (para que Excel en Windows muestre bien los acentos), separador `,`, comillas según RFC 4180, fin de línea `\r\n`.
- **Solo se añaden filas** (append-only). Una fila por **archivo** (la foto y su video son dos filas).
- Columnas:

| columna | ejemplo | notas |
|---|---|---|
| `file_name` | `2024-03-15_142233_9f86d081884c.HEIC` | |
| `sha256` | `9f86d0…` (64 hex) | hash completo |
| `size_bytes` | `2481934` | |
| `resource` | `photo` / `live_video` | |
| `original_filename` | `IMG_1234.HEIC` | nombre de PhotoKit |
| `asset_local_id` | `ABC…/L0/001` | `PHAsset.localIdentifier` |
| `creation_date` | `2024-03-15T14:22:33-03:00` | ISO 8601 con offset |
| `album_local_id` | `…` | |
| `copied_at` | ISO 8601 | |
| `app_build` | `42` | build de CI |

- Parser **tolerante**: si la última línea está incompleta (el disco se desconectó escribiendo), al reconciliar **se trunca el archivo hasta el último `\r\n`** y se registra en el log.

---

## 6. Modelo de datos en la app (SQLite con GRDB)

La base de datos es el **journal de ejecución** y una caché. Nunca es la verdad sobre qué está copiado.

```
destination
  id TEXT PK                 -- = volume.json id
  display_name TEXT
  bookmark BLOB              -- security-scoped bookmark de la carpeta raíz
  created_at, last_seen_at

job
  id INTEGER PK
  destination_id TEXT FK
  album_local_id TEXT
  album_title TEXT
  album_folder TEXT
  state TEXT                 -- queued | running | paused | completed | completed_with_failures | cancelled
  pause_reason TEXT NULL     -- user | app_backgrounded | system_expired | destination_missing | disk_full | photos_permission
  queue_position INTEGER
  total_items, done_items, skipped_items, failed_items INTEGER
  bytes_written INTEGER
  created_at, started_at, finished_at

job_item
  id INTEGER PK
  job_id INTEGER FK
  asset_local_id TEXT
  creation_date TEXT
  is_live_photo INTEGER
  state TEXT                 -- pending | in_progress | done | skipped | failed
  attempts INTEGER
  last_error TEXT NULL
  photo_file_name, photo_sha256, video_file_name, video_sha256 TEXT NULL
  bytes INTEGER
  updated_at
  UNIQUE(job_id, asset_local_id)
```

- **Instantánea del álbum al iniciar el job** (no al encolarlo): se crean las filas `job_item` con los assets del álbum en ese momento, ordenados por `creationDate` ascendente. Lo que se añada después al álbum entra en una ejecución futura (incremental).
- Al arrancar la app, todo `in_progress` vuelve a `pending`.
- Migraciones con `DatabaseMigrator` de GRDB desde el día 1.

---

## 7. Pipeline de copia (núcleo; la prioridad es la confiabilidad)

### 7.1 Procesamiento de un elemento (secuencial)

Para cada `job_item` en estado `pending`:

0. **¿Ya copiado?** Buscar en el índice del `manifest.csv` de la carpeta del álbum (en memoria) la clave `(asset_local_id, resource)`. Si existen todas las filas requeridas (la foto y, si es Live Photo, también el video), los archivos existen y `size_bytes` coincide, entonces `skipped` y se pasa al siguiente.
1. **Comprobaciones previas:** destino accesible, espacio libre ≥ tamaño estimado + **margen de 200 MB** (`volumeAvailableCapacityForImportantUsageKey` o `volumeAvailableCapacityKey`). Si falla, se **pausa el job** (`destination_missing` / `disk_full`), **sin consumir intentos**.
2. **Obtener los recursos:** `PHAssetResource.assetResources(for:)`. Foto = recurso `.photo` (el original). Live Photo = además `.pairedVideo`. Si no hay `.photo`, el elemento falla con "sin recurso original". *(RAW+JPEG con `.alternatePhoto`: fuera de alcance; registrar warning. Ver §19.)*
3. **Exportar la foto a `.fotossd/tmp/<uuid>.tmp`:** `PHAssetResourceManager.requestData(for:options:dataReceivedHandler:completionHandler:)` con `isNetworkAccessAllowed = false`. **Streaming por bloques:** cada bloque se escribe con `FileHandle` y se pasa al `SHA256` incremental. **Nunca cargar el archivo entero en memoria.**
4. **Asegurar el guardado en disco:** `fcntl(fd, F_FULLFSYNC)`; si falla, `fsync(fd)`. Cerrar.
5. **Verificar:** reabrir el `.tmp` con `fcntl(fd, F_NOCACHE, 1)` para **leer del dispositivo y no de la caché del sistema**, recalcular el SHA-256 y compararlo con el del paso 3. Si no coincide, `hash_mismatch` (cuenta como intento fallido).
6. **Confirmar con `rename` atómico:** calcular el nombre final (§5.2).
   - Si el destino **no existe**: `rename(tmp, final)` (mismo volumen, es atómico).
   - Si **existe**: hashear el existente. **Si es igual, borrar el tmp** y seguir: es idempotente y cubre una caída anterior entre el rename y el manifiesto. Si es distinto, sufijo `_2` (§5.2).
   - Mejor esfuerzo: `F_FULLFSYNC` sobre el descriptor del directorio (ignorar el error si exFAT no lo soporta).
7. **Live Photo:** repetir los pasos 3 a 6 con `.pairedVideo` usando el nombre base de la foto.
8. **Registrar en el manifiesto:** añadir las filas (foto y video) a `manifest.csv` y hacer `F_FULLFSYNC` del manifiesto.
9. **Base de datos:** en una transacción, `job_item` pasa a `done` con nombres y hashes, y se actualizan los contadores del `job`.

### 7.2 Por qué es seguro ante una interrupción en cualquier punto
| Se interrumpe entre… | Estado | Al reanudar |
|---|---|---|
| 3–5 | queda un `.tmp` | la reconciliación vacía `tmp/`; el elemento sigue `pending` y se rehace |
| 6 y 8 | archivo final sin fila en el manifiesto | el paso 0 no lo ve como copiado: se reexporta, el paso 6 encuentra el mismo hash, borra el tmp y escribe la fila |
| 8 y 9 | manifiesto completo, base de datos desactualizada | el paso 0 lo salta (`skipped`) |
| durante 8 | última línea del manifiesto truncada | la reconciliación la recorta; equivale al caso entre 6 y 8 |

**Nunca existe un archivo con nombre final que no esté verificado.**

### 7.3 Errores y reintentos
- **Error de elemento** (lectura de PhotoKit, escritura, hash distinto): hasta **3 intentos** con espera de 1 s, 3 s y 9 s. Si se agotan, `failed` con `last_error` legible en español y el job continúa.
- **Error de entorno** (destino desaparecido, disco lleno, permiso de Fotos revocado): **pausa el job sin consumir intentos** y notifica.
- **Destino desaparecido:** detectar los errores de E/S de tipo "no existe" o "volumen no disponible". En estado `paused(destination_missing)`, comprobar periódicamente (cada 2–3 s mientras la app está activa, y al volver a primer plano) si el bookmark resuelve y la raíz es accesible. **Reanudar solo cuando el usuario toque "Reanudar"** (una acción explícita del usuario, que además es requisito del modo de iOS 26).
- Al terminar: `completed` o `completed_with_failures`. Botón **"Reintentar fallidos"**: crea un job nuevo solo con esos `asset_local_id`.

### 7.4 Reconciliación (al seleccionar o reconectar el destino y antes de cada job)
1. Verificar `.fotossd/volume.json` (crearlo si la raíz es nueva).
2. Vaciar `.fotossd/tmp/`.
3. Cargar `albums.csv`.
4. Para la carpeta del álbum del job: parsear `manifest.csv` (recortando la última línea si está rota) y construir el índice en memoria `(asset_local_id, resource) → (file_name, size, sha256)`. Las filas cuyo archivo ya no existe **no cuentan** como copiadas.
5. Registrar un resumen en el log.

### 7.5 Rendimiento orientativo (para mostrar la ETA, no es un requisito)
Aproximadamente 3 MB por foto HEIC y 2–4 MB por video de Live Photo. Con 10.000 elementos son unos 30–60 GB. Cada byte se escribe una vez y se lee una vez (verificación). Con cable USB 3 en un iPhone compatible se espera algo del orden de decenas de minutos a pocas horas, según el SSD y el overhead por archivo. La UI debe mostrar velocidad (MB/s, media móvil) y una ETA.

---

## 8. "El SSD manda": consecuencias

- Si la app se borra o se pierde su base de datos, al volver a elegir la carpeta del SSD se reconstruye el estado de cada álbum desde los manifiestos. Nada se recopia.
- Los `asset_local_id` cambian si el usuario cambia de iPhone. En ese caso el paso 0 no reconoce las fotos, pero el paso 6 detecta el mismo `fecha_hash` con el mismo contenido y solo añade una fila al manifiesto, **sin duplicar archivos**. El costo es reexportar y hashear.
- La lista de álbumes muestra "**X de Y ya en este SSD**", calculado como la intersección de los assets del álbum con el índice de su manifiesto. Se calcula bajo demanda y en segundo plano.

---

## 9. Motor de ejecución

- `CopyEngine` (actor): consume la **cola** de jobs en orden FIFO (`queue_position`), **un job y un archivo a la vez**.
- API: `start()`, `pause(reason:)`, `resume()`, `cancel(job:)`, `enqueue(album:)`, `reorder` (opcional), `retryFailed(job:)`.
- **Punto seguro de parada:** entre elementos, o abortando el elemento en curso (se descarta su `.tmp` y vuelve a `pending`). La cancelación debe responder en menos de 1–2 s.
- Publica el progreso (para la UI y para el sistema): elementos, bytes, velocidad, ETA y archivo actual.

### 9.1 Modo iOS 26 o superior (`#available(iOS 26, *)`)
- Cuando el usuario toca **Iniciar** o **Reanudar**, enviar **una** `BGContinuedProcessingTaskRequest` con el identificador fijo `"<bundle id>.copyqueue"`, título "Copiando fotos al SSD" y subtítulo con el álbum y el conteo.
- **Registrar** el handler (`BGTaskScheduler.shared.register`) antes del `submit`. En el launch handler, enlazar el `CopyEngine` con la tarea:
  - `task.progress.totalUnitCount` = elementos restantes de la cola;
  - actualizar `completedUnitCount` por elemento (el sistema prioriza cortar tareas sin progreso);
  - `task.updateTitle(_:subtitle:)` al cambiar de álbum.
- `expirationHandler`: pedir al motor que pare en un punto seguro y pase a `paused(system_expired)`, luego `setTaskCompleted(success: false)`. Al terminar la cola: `setTaskCompleted(success: true)`.
- Estrategia de envío: `.queue` (la predeterminada). **Si el `submit` lanza un error o el handler nunca se llama, seguir en modo app abierta** y dejarlo en el log. El trabajo **no depende** de la tarea; la tarea solo extiende el tiempo de ejecución.
- Info.plist: `BGTaskSchedulerPermittedIdentifiers` = `["$(PRODUCT_BUNDLE_IDENTIFIER).copyqueue"]`. **[VERIFICAR]** si hace falta también `UIBackgroundModes` → `processing` para `BGContinuedProcessingTask`.
- Si el usuario cierra la app desde el selector de apps, el sistema cancela la tarea **sin avisar**. El diseño de §7 ya lo cubre.
- Ojo: si la herramienta de sideload cambia el bundle ID, el identificador deja de coincidir. Construir el identificador en tiempo de ejecución desde `Bundle.main.bundleIdentifier` y, si el registro falla, usar el modo app abierta.

### 9.2 Modo iOS 18–25 ("app abierta")
- Mientras un job corre: `UIApplication.shared.isIdleTimerDisabled = true` (ajuste "Mantener pantalla encendida", activado por defecto). Restaurarlo al pausar o terminar.
- Al pasar a segundo plano (`scenePhase == .background`): `beginBackgroundTask` → parar en un punto seguro → `paused(app_backgrounded)` → `endBackgroundTask`. Notificación local: "Copia en pausa: abre FotoSSD para continuar".
- Al volver: banner "Copia en pausa" con el botón **Reanudar**.
- Banner informativo permanente en la pantalla de Cola: "En iOS 18 la copia solo avanza con la app abierta. Con iOS 26 puede seguir en segundo plano."

---

## 10. Acceso al SSD

- Elegir la carpeta: `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`.
- `startAccessingSecurityScopedResource()` durante el uso; `stop…` al terminar o pasar a segundo plano sin job activo.
- Guardar el **bookmark** (`bookmarkData()`) en `destination`. Al iniciar, `URL(resolvingBookmarkData:bookmarkDataIsStale:)`; si está `stale`, regenerarlo.
- Al elegir la carpeta: si no existe `.fotossd/volume.json`, crearlo. Si ya existe, reutilizar su `id` (es el mismo destino).
- Mostrar: nombre del volumen, espacio libre y total y, **si es posible**, el tipo de volumen (`volumeTypeNameKey`, **[VERIFICAR]** que esté disponible en iOS). Si no es exFAT, mostrar aviso: "Windows no podrá leer este disco sin software extra".
- **Prueba de escritura** al elegir la carpeta: crear, sincronizar, leer y borrar un archivo pequeño en `.fotossd/tmp/`. Si falla, mostrar un error claro (por ejemplo, disco en solo lectura o NTFS).
- Un único destino activo a la vez en el prototipo (la base de datos permite varios).

---

## 11. PhotoKit

- Permiso: `PHPhotoLibrary.requestAuthorization(for: .readWrite)` (el nivel `.addOnly` no permite leer). Texto de `NSPhotoLibraryUsageDescription`: *"FotoSSD necesita leer tus fotos para copiarlas a tu disco externo. Nunca modifica ni borra tu fototeca."*
- Si el estado es `.limited`: aviso visible "Solo se ven las fotos que autorizaste", con un botón para gestionar la selección o abrir Ajustes.
- Álbumes: `fetchAssetCollections(with: .album, subtype: .any)` y `.smartAlbum` (Recientes, Favoritos, Live Photos, Capturas, Selfies…). Ocultar los álbumes vacíos. Mostrar el conteo de **fotos** (`mediaType == .image`).
- Assets del álbum: `PHAsset.fetchAssets(in:options:)` con predicado `mediaType == image` y orden `creationDate` ascendente.
- Live Photo: `asset.mediaSubtypes.contains(.photoLive)` y recurso `.pairedVideo`.
- Observar `PHPhotoLibraryChangeObserver` solo para refrescar la lista de álbumes. **No** modificar un job en curso.

---

## 12. Notificaciones locales

- Pedir permiso la primera vez que se inicia un job.
- Enviar **solo si la app no está activa**:
  - "✅ «Vacaciones 2024» copiado: 1.234 fotos (12 saltadas)."
  - "⚠️ «…» terminó con 8 fallidos. Abre la app para reintentar."
  - "⏸️ Copia en pausa: SSD desconectado / disco lleno / abre la app para continuar."
- Ajuste para desactivarlas.

---

## 13. Pantallas (UI en español)

Tres pestañas: **Álbumes**, **Cola**, **Más**.

1. **Álbumes**
   - Arriba, una tarjeta de destino: "SSD: <nombre> · 412 GB libres" o "Sin destino: Elegir carpeta en SSD". Estado conectado o desconectado.
   - Lista de álbumes: título, nº de fotos, "X de Y ya en este SSD" (cargado bajo demanda), botón **Agregar a la cola** (desactivado si no hay destino o el álbum ya está en la cola).
   - Búsqueda por nombre.
2. **Cola**
   - **Job actual:** álbum, barra de progreso, `n / total`, MB escritos, MB/s, ETA, archivo actual, contadores (copiadas, saltadas, fallidas). Botones **Pausar / Reanudar** y **Cancelar** (con confirmación).
   - Banner de pausa con el motivo en lenguaje claro y la acción correspondiente.
   - **En cola:** lista reordenable (opcional) y eliminable.
   - **Terminados:** resumen por job y botón **Reintentar fallidos**. Detalle: lista de fallidos con su error.
   - Banner del modo de ejecución (§9.2).
3. **Más**
   - **Destino:** cambiar carpeta, información del volumen, "Volver a escanear manifiestos".
   - **Ajustes:** mantener pantalla encendida, notificaciones.
   - **Registro:** visor de logs (filtro por nivel) y botón **Compartir** (hoja de compartir de iOS).
   - **Acerca de:** versión y **build de CI**, versión de iOS, modo de ejecución detectado.

### 13.1 Criterios de UX
- Cada estado de error tiene un mensaje en español y **una acción concreta**.
- Ninguna acción destructiva sin confirmación (en el prototipo, solo "Cancelar job").
- Dynamic Type y VoiceOver con etiquetas razonables. Áreas táctiles de al menos 44 pt.
- La UI nunca se bloquea: todo el trabajo de PhotoKit y de E/S fuera del main actor.

### 13.2 Tema visual
- El usuario entregará una **base CSS**. Crear `Theme.swift` con tokens (colores, espaciados, radios, tipografía) que **mapeen 1:1** las variables CSS (`--color-*`, `--space-*`, `--radius-*`, `--font-*`).
- Mientras no llegue el CSS, usar valores del sistema detrás de la misma capa de tokens, para cambiarlos sin tocar las vistas.
- Soportar modo claro y oscuro.

---

## 14. Logging y diagnóstico (sustituye al depurador)

- `os.Logger` con categorías (`engine`, `photos`, `destination`, `db`, `bg`, `ui`).
- Además, un **archivo de log propio** en `Documents/logs/`, rotativo (3 × 5 MB), en texto con timestamp ISO, nivel, categoría y mensaje.
- `UIFileSharingEnabled = YES` y `LSSupportsOpeningDocumentsInPlace = YES`, para que los logs se vean en la app **Archivos → En mi iPhone → FotoSSD**.
- Registrar: inicio y fin de cada job, reconciliación, cada error con contexto (asset, archivo, intento), cambios de modo de ejecución, resultado de `submit` y expiración de la tarea en segundo plano, espacio libre al iniciar.
- **No** registrar el contenido de las fotos ni datos de ubicación.

---

## 15. Proyecto y CI

### 15.1 Estructura propuesta del repo
```
/project.yml                 # XcodeGen
/FotoSSD/
  App/                       # FotoSSDApp, AppDelegate (registro de BGTask), entorno
  Features/Albums, Queue, More
  Core/
    Photos/                  # PhotoSource (protocolo) + PhotoKitSource
    Destination/             # DestinationStore, bookmarks, FS helpers (fullfsync, nocache)
    Manifest/                # CSV writer/parser tolerante, AlbumsIndex
    Engine/                  # CopyEngine, ItemPipeline, Reconciler, RetryPolicy
    Execution/               # ExecutionMode: ContinuedProcessing (iOS 26) | Foreground
    Persistence/             # GRDB: modelos, migraciones
    Notifications/
    Logging/
  Theme/
  Resources/Info.plist, Assets
/FotoSSDTests/
/.github/workflows/build.yml
/docs/                       # este documento y la guía
```

### 15.2 `project.yml` (claves relevantes)
- `deploymentTarget: iOS 18.0`, solo iPhone (`TARGETED_DEVICE_FAMILY = 1`).
- Paquete SPM: GRDB.
- `CURRENT_PROJECT_VERSION` inyectable desde CI (`github.run_number`); `MARKETING_VERSION` 0.1.0.
- Firma: `CODE_SIGNING_ALLOWED=NO` en CI (la firma la hace el usuario al instalar).
- Info.plist: `NSPhotoLibraryUsageDescription`, `BGTaskSchedulerPermittedIdentifiers`, `UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`, `CFBundleDisplayName = FotoSSD`.

### 15.3 Workflow de GitHub Actions (esqueleto)
```yaml
name: build-ipa
on:
  workflow_dispatch:
  push:
    tags: ["v*"]
  pull_request:
concurrency:
  group: build-${{ github.ref }}
  cancel-in-progress: true
jobs:
  build:
    runs-on: macos-26
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v4
      - name: Xcode version
        run: xcodebuild -version
      - name: Install XcodeGen
        run: brew install xcodegen
      - name: Generate project
        run: xcodegen generate
      - name: Unit tests (simulator)
        run: |
          xcodebuild test -project FotoSSD.xcodeproj -scheme FotoSSD \
            -destination 'platform=iOS Simulator,name=iPhone 17 Pro' | xcbeautify || exit 1
      - name: Archive (unsigned)
        run: |
          xcodebuild archive -project FotoSSD.xcodeproj -scheme FotoSSD \
            -configuration Release -destination 'generic/platform=iOS' \
            -archivePath build/FotoSSD.xcarchive \
            CURRENT_PROJECT_VERSION=${{ github.run_number }} \
            CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
      - name: Package IPA
        run: |
          mkdir -p build/Payload
          cp -R build/FotoSSD.xcarchive/Products/Applications/FotoSSD.app build/Payload/
          (cd build && zip -qry FotoSSD-${{ github.run_number }}-unsigned.ipa Payload)
      - uses: actions/upload-artifact@v4
        with:
          name: FotoSSD-ipa-${{ github.run_number }}
          path: build/*.ipa
          retention-days: 14
```
Notas para Claude Code:
- Elegir un simulador que exista en la imagen (listarlos con `xcrun simctl list devices available`). Si `xcbeautify` no está instalado, quitar el pipe.
- Los minutos de macOS son caros en repos privados. Por eso **no** hay build en cada push a `main`, solo manual, por tag y en PR. Si el repo es público, se puede añadir `push: branches: [main]`.
- Opcional: en tags `v*`, adjuntar el `.ipa` a un GitHub Release.

---

## 16. Pruebas

### 16.1 Unitarias (CI, simulador)
Abstraer `PhotoSource` y el sistema de archivos del destino (con una carpeta temporal) para probar:
- sanitización de nombres de carpeta (caracteres prohibidos, nombres reservados de Windows, colisiones);
- nombre de archivo (fecha, zona horaria, `sin-fecha`, mayúsculas de la extensión, nombre base de la Live Photo);
- manifiesto: escritura con BOM y CRLF, parser con línea truncada, escape de comas y comillas;
- pipeline: copia correcta; hash distinto (con un FS falso que corrompe); **inyección de fallos en cada paso del §7.2** y verificación de que al reanudar no hay archivos finales sin verificar, ni duplicados, ni filas perdidas;
- reintentos y clasificación de errores de elemento frente a errores de entorno;
- "SSD manda": borrar la base de datos, reconciliar y confirmar que no se recopia nada.

### 16.2 Manuales en el dispositivo (checklist)
- [ ] Elegir la carpeta del SSD y que se recuerde tras cerrar la app.
- [ ] Copiar un álbum pequeño (unas 20 fotos con Live Photos) y abrir los archivos y el `manifest.csv` en Windows.
- [ ] **Desconectar el cable** en mitad de la copia: el job queda en pausa; reconectar, Reanudar, sin errores ni basura.
- [ ] **Cerrar la app desde el selector de apps** en mitad de la copia: al reabrir y reanudar, sin duplicados.
- [ ] Llenar el disco (o usar un pendrive pequeño): pausa `disk_full`.
- [ ] Volver a ejecutar el mismo álbum: todo `skipped`, rápido.
- [ ] Borrar la app, reinstalar y volver a elegir la carpeta: sigue todo `skipped`.
- [ ] Álbum de unas 1.000 fotos: medir MB/s y ETA.
- [ ] (iOS 26) Salir de la app durante un job: progreso del sistema visible; cancelar desde la UI del sistema → pausa limpia.

---

## 17. Hitos sugeridos

| Hito | Entregable | Valida |
|---|---|---|
| **M0** | App "hola mundo" con XcodeGen y CI que produce el `.ipa`; **el usuario la instala con Sideloadly** | Toda la cadena gratuita, **antes de escribir funcionalidad** |
| M1 | Elegir carpeta, bookmark, prueba de escritura, `volume.json`, pantalla de destino | Acceso real al SSD |
| M2 | Permiso de Fotos, lista de álbumes, copiar **una** foto con streaming, hash, verificación y rename | Núcleo de E/S |
| M3 | Pipeline completo + GRDB + manifiesto + reconciliación + reintentos | Confiabilidad |
| M4 | Cola, pausar/reanudar/cancelar, progreso/ETA, reintentar fallidos, UI de Cola | UX |
| M5 | Modo iOS 26 (`BGContinuedProcessingTask`), modo app abierta, notificaciones | Segundo plano |
| M6 | Logs, visor, tests de inyección de fallos, checklist manual, tema CSS | Endurecimiento |

---

## 18. Glosario rápido
- **Job:** copia de un álbum a su carpeta en el SSD.
- **Elemento:** un `PHAsset` (foto, o foto + video si es Live Photo).
- **Punto seguro:** momento en que parar no deja nada a medias con nombre final.
- **Reconciliación:** limpieza y lectura del estado real del SSD antes de trabajar.

---

## 19. Pendiente de decidir con el usuario (no asumir)
1. ~~Nombre de la app y bundle ID~~ **Decidido:** FotoSSD, `cl.fotossd.app`. Tarea iOS 26: `cl.fotossd.app.copyqueue`.
2. ~~Repo público o privado~~ **Decidido:** público. Rama `main`; el workflow también corre en cada push a `main`.
3. ~~Modo de lenguaje Swift~~ **Decidido:** Swift 5 con strict concurrency `targeted`.
4. ~~Zona horaria del nombre de archivo~~ **Decidido:** la del dispositivo.
5. ~~Fotos RAW+JPEG (`.alternatePhoto`)~~ **Decidido:** ignorar, con un warning en el log.
6. ¿Reordenar la cola manualmente? (opcional en el prototipo).
7. Base CSS: pendiente de entrega.
