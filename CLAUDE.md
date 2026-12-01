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
- **M1** (destino en SSD: carpeta, bookmark, prueba de escritura, `volume.json`, pantalla de destino): implementado, **pendiente de confirmar en el iPhone** con el SSD.
- M2–M6: ver spec §17.

## Decisiones tomadas con el usuario fuera de la spec
- **M1**: el bookmark va en GRDB desde M1 (`DatabaseMigrator`, tabla `destination` + columna `is_active`; un índice único parcial garantiza un solo destino activo; los destinos anteriores se conservan inactivos).
- **M1**: el logger de archivo (spec §14) se adelantó a M1, sin visor (el visor y Compartir quedan para M6).
- **M1**: `TabView` completo desde M1 (Álbumes con la tarjeta de destino, Cola provisional, Más → Destino y Acerca de).
- **M1**: se **rechazan** las carpetas que no estén en un disco externo: mismo `volumeIdentifier` que el contenedor de la app ⇒ interno. Si iOS no da el dato (o es incoherente), se acepta y se registra un warning.
- **M1**: `volume.json` dañado o con `formatVersion` > 1 ⇒ error y **no se toca**. Al recomprobar un destino guardado no se escribe nada; si falta `volume.json` o el id no coincide ⇒ "elegir carpeta de nuevo".
- **M1**: la conexión del SSD se comprueba al abrir la app, al volver a primer plano y con "Comprobar de nuevo" (el sondeo cada 2–3 s es solo para jobs en pausa, M4).
- **M1**: el aviso "no es exFAT" solo se muestra si el tipo se identifica con certeza (`volumeTypeNameKey`, iOS 16.4+, verificado); si iOS no lo reconoce, se muestra "No se pudo determinar" sin aviso.

## Decisiones pendientes (spec §19)
Zona horaria del nombre de archivo, RAW+JPEG, reordenar la cola, base CSS. Preguntar antes del hito que las necesite.
