# 🚀 Neovim & LazyVim Configuration

Configuración personalizada de **Neovim** basada en la distribución moderna y modular **[LazyVim](https://lazyvim.github.io/)**, optimizada para desarrollo backend y de sistemas (**Rust** / **Java & Spring Boot** / **Python** / Go / .NET / Docker), frontend/web (Live Server), integración con GitHub y asistencia por inteligencia artificial mediante **Antigravity CLI (AGY)** y **Kiro CLI**.

---

## 📁 Estructura del Proyecto

```text
~/.config/nvim/
├── init.lua                 # Punto de entrada de Neovim
├── lazyvim.json             # Extras y módulos activos de LazyVim
├── lazy-lock.json           # Bloqueo de versiones y commits de plugins
├── stylua.toml              # Reglas de formato para código Lua (StyLua)
├── .neoconf.json            # Configuración para Neoconf (LSP & linters)
├── README.md                # Documentación de la configuración
└── lua/
    ├── config/              # Configuraciones del núcleo
    │   ├── lazy.lua         # Inicialización del gestor de paquetes lazy.nvim
    │   ├── keymaps.lua      # Atajos de teclado y registro en Which-Key
    │   ├── options.lua      # Opciones globales del editor (vim.opt / vim.g)
    │   └── autocmds.lua     # Comandos automáticos (recarga en segundo plano, etc.)
    │
    └── plugins/             # Módulos y plugins personalizados
        ├── antigravity.lua  # Integración dual (flotante/split) para Antigravity CLI (agy)
        ├── auto-save.lua    # Guardado automático inteligente (auto-save.nvim)
        ├── colorscheme.lua  # Esquema de color principal (solarized-osaka.nvim con transparencia)
        ├── dap.lua          # Interfaz profesional de depuración (layouts DAP UI, flotantes, winbars y virtual text)
        ├── java.lua         # Ecosistema Java & Spring Boot (JDTLS, STS4, Motor .env, DAP, Neotest, Initializr)
        ├── kiro.lua         # Integración y terminal flotante para Kiro CLI (+ indicador en Lualine)
        ├── live-server.lua  # Servidor local con recarga en vivo (live-server.nvim)
        ├── lualine.lua      # Barra de estado estilo píldora con indicadores de AGY, Kiro, Spring y Cargo
        ├── octo.lua         # Gestión de Issues, PRs y Notificaciones de GitHub
        ├── python.lua       # Ecosistema Python (basedpyright, ruff, debugpy, pytest, neogen)
        ├── rust.lua         # Ecosistema Rust (rustaceanvim, Runner Snacks, Motor .env/SQLx, crates.nvim, codelldb, neotest)
        ├── smear-cursor.lua # Animaciones del cursor (deshabilitadas en Kitty)
        ├── snacks.lua       # Configuración centralizada de Snacks (Dashboard, Explorer y Picker)
        └── ui.lua           # Cohesión visual (blink.cmp, noice, which-key Helix, bufferline offsets y dropbar)
```

---

## ⚡ Requisitos y Dependencias

Para el funcionamiento completo de todos los módulos:

1. **Neovim**: `>= 0.10.0` (Probado en `0.12+`).
2. **Nerd Font**: Requerido para iconos en Lualine, Which-Key y Snacks.
3. **Rust & Cargo (`rustup`)**:
   - Toolchain `stable` con `rustc`, `cargo`, `clippy`, `rustfmt` y `rust-src`.
   - `rust-analyzer` instalado vía `rustup component add rust-analyzer` (nunca desde Mason para evitar incompatibilidades de ABI en *proc-macros*).
   - `codelldb` gestionado automáticamente mediante `mason.nvim` para depuración DAP; opcionalmente `cargo-nextest` para ejecución paralela de tests.
4. **Java, Spring Boot & SDKMAN**:
   - JDK principal detectado dinámicamente desde `JAVA_HOME`, `$SDKMAN_DIR/candidates/java/current` (ej. Java 21 LTS) o `PATH`, con descubrimiento automático de múltiples JDKs instalados en `~/.sdkman/candidates/java/*`.
   - Herramientas gestionadas automáticamente vía `mason.nvim`: `jdtls` (con soporte automático para **Lombok**), `vscode-spring-boot-tools` (Spring Tools 4 LSP), `java-debug-adapter`, `java-test` y `google-java-format`.
   - `curl` y `unzip` instalados en el sistema para la generación de proyectos desde `start.spring.io` con `spring-initializr.nvim`.
5. **Node.js & npm**:
   - Requerido para utilidades web como `live-server`.
6. **Antigravity CLI (`agy`) & Kiro CLI (`kiro-cli`)**:
   - Disponibles en `$PATH` para sesiones interactivas de IA, edición contextual y análisis de diagnósticos LSP.
7. **GitHub CLI (`gh`)**:
   - Autenticado (`gh auth login`) para el funcionamiento de `octo.nvim`.
8. **StyLua / Formatters**: Gestionados automáticamente mediante `mason.nvim` y `conform.nvim`.

---

## 🧩 Extras de LazyVim Habilitados (`lazyvim.json`)

| Extra | Descripción |
|---|---|
| `lazyvim.plugins.extras.coding.neogen` | Generación automática de docstrings y anotaciones (`<leader>cn`) |
| `lazyvim.plugins.extras.coding.yanky` | Historial avanzado de portapapeles y pegado cíclico |
| `lazyvim.plugins.extras.dap.core` | Depuración integrada con `nvim-dap`, `nvim-dap-ui` y texto virtual |
| `lazyvim.plugins.extras.editor.refactoring` | Refactorización de código (`extract`, `inline`, debug prints) |
| `lazyvim.plugins.extras.lang.docker` | Soporte para Dockerfile y Docker Compose |
| `lazyvim.plugins.extras.lang.dotnet` | Soporte para C# y .NET (Omnisharp/Roslyn) |
| `lazyvim.plugins.extras.lang.go` | Soporte completo para Go (`gopls`, `gofumpt`, `delve`, `neotest-golang`) |
| `lazyvim.plugins.extras.lang.java` | Soporte completo para Java mediante `nvim-jdtls`, DAP y testing |
| `lazyvim.plugins.extras.lang.json` | Soporte de esquemas JSON con `SchemaStore` |
| `lazyvim.plugins.extras.lang.python` | Soporte profesional para Python (`basedpyright`, `ruff`, `venv-selector`, DAP, Neotest) |
| `lazyvim.plugins.extras.lang.rust` | Soporte profesional para Rust (`rustaceanvim`, `crates.nvim`, `codelldb` DAP y `neotest`) |
| `lazyvim.plugins.extras.lang.toml` | Validación, autocompletado y formato para `Cargo.toml` y `pyproject.toml` (`taplo`) |
| `lazyvim.plugins.extras.lang.yaml` | Validación y autocompletado para YAML |
| `lazyvim.plugins.extras.test.core` | Ejecución y depuración de tests con `neotest` + integración con `trouble.nvim` |
| `lazyvim.plugins.extras.util.mini-hipatterns` | Resaltado de colores hexadecimales e hiperpatrones |

---

## ⌨️ Guía de Atajos de Teclado (Cheat Sheet)

### 🚀 Antigravity (`agy` CLI — `lua/plugins/antigravity.lua`)
| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>ag` | Normal / Terminal | Mostrar / Ocultar terminal **AGY Flotante** |
| `<leader>av` | Normal / Terminal | Mostrar / Ocultar terminal **AGY en Split Lateral Derecho** |
| `<leader>aA` | Normal / Terminal | Mostrar / Ocultar panel multi-agente **`agy agentview`** |
| `<leader>ac` | Normal | Menú de sesiones AGY (`--continue`, `--resume`, `--mode accept-edits`, `--sandbox`, `--add-dir`, reiniciar raíz) |
| `<leader>ae` | Normal / Visual | Editar selección o línea actual con instrucción en AGY (`-i` / *bracketed paste*) |
| `<leader>aa` | Normal / Visual | Preguntar a AGY sobre la selección o línea actual |
| `<leader>ab` | Normal / Visual | Consulta rápida **`/btw`** sobre selección o línea (**sin ensuciar el historial ni gastar contexto futuro**) |
| `<leader>at` | Normal / Visual | Generar y ejecutar tests unitarios para la selección o función |
| `<leader>af` | Normal | Enviar el archivo actual completo a AGY (con instrucción opcional) |
| `<leader>ad` | Normal | Enviar diagnósticos LSP priorizados (filtra a `ERROR`/`WARN` si existen para ahorrar tokens) |
| `<leader>aq` | Normal | Enviar Quickfix o elegir alcance de búferes (visibles en splits, específico o todos) |
| `<leader>ar` | Normal | Menú Git con AGY (*Code Review* excluyendo lockfiles, *Conventional Commit* efímero con `agy -p --effort low`, conflictos, resumen) |
| `<leader>as` | Normal / Visual | Selector interactivo de *Slash Commands* (`/btw`, `/plan`, `/compact`, `/clear`, `/boost`, `/grill-me`, `/goal`, `/teamwork`, `/learn`, `/resume`, `/usage`, `/config`, `/hooks`) |

### 🤖 Kiro CLI (`lua/plugins/kiro.lua`)
Integración independiente de Antigravity. Usa una terminal flotante propia (`count = 2`) con `kiro-cli chat --trust-workspace` y muestra el indicador `🤖 Kiro` en Lualine mientras la sesión está activa.

| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>kk` | Normal / Terminal | Abrir/Cerrar terminal interactiva de **Kiro CLI** |
| `<leader>ke` | Normal / Visual | Editar la selección o línea actual con una instrucción |
| `<leader>ka` | Normal / Visual | Preguntar a Kiro sobre la selección o línea actual |
| `<leader>kf` | Normal | Enviar el archivo actual (instrucción opcional) |
| `<leader>kd` | Normal | Enviar los diagnósticos LSP del archivo para su corrección |
| `<leader>kr` | Normal | Abrir Kiro reanudando la última conversación del directorio (`--resume`) |

### ☕ Java & Spring Boot (`nvim-jdtls`, `spring-boot.nvim`, Motor `.env`, `spring-initializr.nvim`)
| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>jr` | Normal | **▶️ Ejecutar Spring Boot (`spring-boot:run` / `bootRun`) con carga automática de `.env`** |
| `<leader>jp` | Normal | **🌱 Ejecutar Spring Boot seleccionando Perfil (`SPRING_PROFILES_ACTIVE`) + `.env`** |
| `<leader>jd` | Normal | **🐞 Depurar Spring Boot (DAP) con inyección automática de variables `.env`** |
| `<leader>js` | Normal / Terminal | Mostrar / Ocultar la consola inferior de Spring Boot |
| `<leader>jS` | Normal | Detener el proceso activo de Spring Boot |
| `<leader>je` | Normal | **🔐 Inspeccionar variables `.env` detectadas** (enmascara secretos automáticamente) |
| `<leader>jo` | Normal | **📄 Abrir (o crear) el archivo `.env`** en la raíz del proyecto |
| `<leader>jm` | Normal | **🔨 Ejecutar tareas Maven / Gradle** (`clean compile`, `test`, `package`, etc.) con `.env` |
| `<leader>jI` | Normal | **🌱 Abrir Spring Initializr TUI** (`:SpringInitializr`) para configurar un nuevo proyecto |
| `<leader>jG` | Normal | **🏗️ Generar y descargar proyecto Spring Boot** (`:SpringGenerateProject`) |
| `<leader>jO` / `<leader>co` | Normal (`.java`) | Organizar imports con JDTLS (sin colapsar en `import *`) |
| `<leader>ju` | Normal (`.java`) | Actualizar configuración del proyecto Maven/Gradle en JDTLS |
| `<leader>jt` / `<leader>jT` | Normal (`.java`) | Depurar método de test bajo el cursor / clase de test completa (JDTLS + `.env`) |
| `<leader>tr` / `<leader>tt` / `<leader>td` | Normal (`.java`) | Ejecutar test cercano / archivo / depurar test con Neotest (`neotest-java`) |
| `<leader>jn` | Normal (`.java`) | Menú general de nuevo artefacto Java (`java-creator-nvim`) |
| `<leader>jc` / `<leader>ji` | Normal (`.java`) | Crear nueva `Class` / nueva `Interface` |
| `<leader>jR` / `<leader>jE` | Normal (`.java`) | Crear nuevo `Record` / nuevo `Enum` |
| `<leader>cn` | Normal (`.java`) | Generar comentario de documentación Javadoc (`neogen`) |
| `<leader>cxv` / `<leader>cxc` | Normal / Visual | Extraer variable / extraer constante (JDTLS) |
| `<leader>cxm` | Visual | Extraer método (JDTLS) |

### 🦀 Rust & Gestión de Crates (`rustaceanvim`, Cargo Runner, `.env` & `crates.nvim`)
| Atajo | Modo | Descripción |
|---|---|---|
| `K` | Normal / Visual (`.rs` / `Cargo.toml`) | **Hover inteligente**: acciones en `.rs` (Normal), tipo de sub-expresión (Visual) y popup `crates.nvim` vs `taplo` (`Cargo.toml`) |
| `<leader>Ra` | Normal / Visual (`.rs` / `Cargo.toml`) | Acciones de código agrupadas (`RustLsp codeAction` en `.rs`) / Subir crate a versión mayor (`Cargo.toml`) |
| `<leader>Rr` / `<leader>Rl` | Normal (`.rs` / `Cargo.toml`) | Ejecutar binario en **Cargo Runner (`Snacks.terminal`)** / repetir último ejecutable (`Cargo.toml`: recargar crates) |
| `<leader>Rn` / `<leader>RN` | Normal (`.rs`) | Ejecutar test o **doctest** de Cargo (`RustLsp testables` / repetir último `testables!`) |
| `<leader>Rb` / `<leader>RL` | Normal (`.rs`) | **🐞 Seleccionar y depurar ejecutable/test (`RustLsp debuggables`)** / repetir última depuración (`Cargo.toml`: abrir `lib.rs`) |
| `<leader>RT` / `<leader>RS` | Normal (`.rs` / `Cargo.toml`) | **🖥️ Mostrar/Ocultar consola Cargo Runner (`count = 4`)** / Detener proceso Cargo activo |
| `<leader>Rt` | Normal (`.rs` / `Cargo.toml`) | **🎯 Selector de target `rustup`** (Linux, Windows MSVC, Wasm...) en `.rs` / Alternar virtual text en `Cargo.toml` |
| `<leader>Rq` / `<leader>Rv` | Normal (`.rs`) | **🗄️ Alternar `SQLX_OFFLINE=true` en caliente** / **🔐 Inspeccionar variables `.env` activas** |
| `<leader>Re` / `<leader>RE` | Normal (`.rs`) | Expandir macro recursivamente (`expandMacro`) / Explicar código de error de `rustc` (`explainError`) |
| `<leader>Rd` / `<leader>Rg` | Normal (`.rs`) | Renderizar diagnóstico completo de Cargo / Saltar a diagnósticos relacionados (borrow checker) |
| `<leader>Rc` / `<leader>RD` | Normal (`.rs` / `Cargo.toml`) | Abrir `Cargo.toml` del crate / Abrir documentación en `docs.rs` (o docs locales offline) |
| `<leader>Rp` / `<leader>RO` | Normal (`.rs`) | Navegar al módulo padre (`parentModule`) / Abrir archivo de log de `rust-analyzer` (`logFile`) |
| `<leader>Rm` / `<leader>Rw` | Normal (`.rs`) | Reconstruir *proc-macros* (`rebuildProcMacros`) / Recargar *workspace* Cargo (`reloadWorkspace`) |
| `<leader>RJ` / `<leader>R[` / `<leader>R]` | Normal / Visual (`.rs`) | Unir líneas (`joinLines`) / Mover ítem AST hacia arriba o abajo (`moveItem up/down`) |
| `<leader>Rf` / `<leader>Rx` | Normal (`.rs`) | Ejecutar / Cancelar chequeo en segundo plano (`RustLsp flyCheck run/cancel`) |
| `<leader>Rk` | Normal (`.rs`) | **⚡ Alternar en caliente modo ligero (`cargo check`) / auditoría (`cargo clippy --no-deps`)** |
| `<leader>RF` | Normal (`.rs`) | **🧩 Alternar en caliente `cargo.features` (`{}` ↔ `"all"`)** |
| `<leader>Rp` / `<leader>Rv` / `<leader>Rf` / `<leader>Rd` | Normal (`Cargo.toml`) | Popups interactivos de ficha del crate, versiones (con fecha), *features* y dependencias (`crates.nvim`) |
| `<leader>Ri` / `<leader>Rx` | Normal (`Cargo.toml`) | Expandir dependencia simple a *inline table* / Extraer crate a sección `[dependencies.<crate>]` |
| `<leader>Ru` / `<leader>RU` | Normal / Visual (`Cargo.toml`) | Actualizar crate(s) / todos los crates en rango compatible |
| `<leader>RA` | Normal (`Cargo.toml`) | Subir todos los crates a última versión mayor (*upgrade all*) |
| `<leader>RH` / `<leader>RR` / `<leader>RC` | Normal (`Cargo.toml`) | Abrir Homepage, Repositorio Git o ficha en `crates.io` |
| `<leader>cn` | Normal (`.rs`) | Generar documentación `///` en formato `rustdoc` (`neogen`) |
| `<leader>tr` / `<leader>tt` / `<leader>td` | Normal (`.rs`) | Ejecutar test cercano / archivo / depurar test con DAP (`rustaceanvim.neotest` + `.env`) |
| `<leader>uh` | Normal | Alternar *Inlay Hints* de tipos, parámetros y cadenas de métodos |

###  Depuración Profesional (`lua/plugins/dap.lua`)
| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>db` / `<leader>dB` | Normal | Alternar breakpoint / breakpoint condicional |
| `<leader>dM` / `<leader>dX` | Normal | Colocar **LogPoint** (log sin pausa) / limpiar todos los breakpoints |
| `<leader>dc` / `<leader>da` | Normal | Iniciar o continuar depuración / ejecutar con argumentos |
| `<leader>dO` / `<leader>di` / `<leader>do` | Normal | *Step Over* / *Step Into* / *Step Out* |
| `<leader>du` / `<leader>dU` | Normal | Alternar **DAP UI completa** / restaurar proporciones originales |
| `<leader>dS` / `<leader>dK` | Normal | Alternar solo **Sidebar** (Scopes/Stack/Watches) / solo **Consola + REPL** |
| `<leader>df` | Normal | Selector interactivo de paneles DAP en **ventana flotante centrada** |
| `<leader>dL` / `<leader>dW` | Normal | Abrir **Breakpoints** o **Watches** en ventana flotante (con o sin sesión) |
| `<leader>de` | Normal / Visual | Evaluar expresión bajo el cursor (`1x` inspeccionar, `2x` entrar al float) |
| `<leader>dv` | Normal | Alternar texto virtual de valores de variables al final de línea (`eol`) |
| `<leader>dt` / `<leader>dq` | Normal | Terminar sesión (conserva consola abierta) / **Terminar y cerrar DAP UI** |

### 🐍 Python, Testing (Neotest) y Refactoring
| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>cv` | Normal (Python) | Seleccionar entorno virtual (`venv-selector.nvim`) |
| `<leader>cn` | Normal | Generar docstring en formato Google (`neogen`) |
| `<leader>cf` | Normal / Visual | Ordenar imports y formatear con Ruff (`conform.nvim`) |
| `<leader>dPt` / `<leader>dPc` | Normal (Python) | Depurar método o clase de test (`dap-python` + `pytest`) |
| `<leader>tr` / `<leader>tt` | Normal | Ejecutar test más cercano / todos los tests del archivo (`neotest`) |
| `<leader>td` | Normal | Depurar el test más cercano con DAP |
| `<leader>ts` / `<leader>to` | Normal | Panel resumen de tests / ver salida del test |
| `<leader>rf` / `<leader>rx` | Visual | Extraer función / extraer variable (`refactoring.nvim`) |

### 🎨 Interfaz y Breadcrumbs (`lua/plugins/ui.lua`)
| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>ub` | Normal | Navegar interactivamente por la barra superior de *breadcrumbs* (`dropbar.nvim`) |

### 🌐 Live Server (`live-server.nvim`)
| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>ls` | Normal | Iniciar servidor de desarrollo en vivo (**Live Server**) |
| `<leader>lx` | Normal | Detener servidor en vivo |

### 💾 Autoguardado (`auto-save.nvim`)
| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>ua` | Normal | Alternar (Toggle) guardado automático activado/desactivado |

### 🐙 GitHub (`octo.nvim` con Snacks Picker)
| Atajo | Modo | Descripción |
|---|---|---|
| `<leader>oi` | Normal | Listar Issues del repositorio |
| `<leader>op` | Normal | Listar Pull Requests |
| `<leader>od` | Normal | Listar Discusiones de GitHub |
| `<leader>on` | Normal | Listar Notificaciones de GitHub |
| `<leader>os` | Normal | Búsqueda global en GitHub dentro del repo |

---

## ✨ Características y Ajustes Destacados

### 🔄 Autorecarga Inteligente de Búfers
En [lua/config/autocmds.lua](file:///home/rmachicm/.config/nvim/lua/config/autocmds.lua), el autocomando `AgentAutoRead` ejecuta `checktime` al recuperar foco (`FocusGained`), salir de la terminal (`TermLeave`/`TermClose`) o al pausar el cursor (`CursorHold`). Esto asegura que cualquier cambio realizado por un agente de IA o proceso externo se refleje al instante en tu búfer sin riesgo de sobreescritura accidental.

### 💾 Autoguardado No Intrusivo al Cambiar de Búfer o Vista
Con [lua/plugins/auto-save.lua](file:///home/rmachicm/.config/nvim/lua/plugins/auto-save.lua), los archivos modificados (incluido Rust) se guardan de forma automática e inmediata únicamente al cambiar de búfer (`BufLeave`), cambiar de vista/*split* (`WinLeave`), cambiar de aplicación (`FocusLost`) o cerrar/suspender Neovim (`QuitPre`, `VimSuspend`), desactivando `defer_save` para no guardar mientras escribes. Utiliza `noautocmd = true` y `lockmarks = true` para escribir silenciosamente en disco sin reformatear, sin mover el cursor ni alterar marcas al navegar entre paneles (el formateo con `conform.nvim` y `checkOnSave` se ejecutan cuando guardas explícitamente con `:w`).

### ☕ Ecosistema Profesional de Java, Spring Boot y Motor Nativo de `.env`
En [lua/plugins/java.lua](file:///home/rmachicm/.config/nvim/lua/plugins/java.lua), se configura una suite integral para desarrollo empresarial con **Java 21+** y **Spring Boot**:
1. **LSP Avanzado (`mfussenegger/nvim-jdtls`) + Multi-JDK (SDKMAN)**:
   - Resuelve dinámicamente `JAVA_HOME` (priorizando `vim.env.JAVA_HOME`, `$SDKMAN_DIR/candidates/java/current` y `PATH`) y escanea `~/.sdkman/candidates/java/*` para registrar automáticamente todos los JDKs instalados en `java.configuration.runtimes`.
   - Inyecta `lombok.jar` (`-javaagent`), optimiza la JVM (`-Xmx4G`, `-XX:+UseG1GC`), activa *Inlay Hints* de nombres de parámetros, evita imports comodín (`starThreshold = 9999`) y preconfigura *static imports* favoritos para **JUnit 5, AssertJ, Mockito y Spring MockMvc**.
2. **Spring Tools 4 Oficial (`JavaHello/spring-boot.nvim`)**:
   - Conecta `vscode-spring-boot-tools` con JDTLS para ofrecer autocompletado, validación y documentación en `application.properties` y `application.yml`, además de navegación inteligente por anotaciones y beans de Spring (`@RestController`, `@Bean`, `@Value`, etc.).
3. **Motor Nativo de Carga Automática de `.env`**:
   - **Lectura en caliente**: Busca y fusiona automáticamente `.env`, `.env.local` y `.env.<profile>` tanto en la raíz del proyecto como en subdirectorios `backend/`. Soporta `export KEY=VAL`, comentarios `#`, comillas simples/dobles e interpolación `${VAR}`.
   - **Inyección transparente en `nvim-dap`**: Un hook en `dap.listeners.on_config` intercepta cualquier sesión de depuración Java (`<leader>dc`, `<leader>jd`, `<leader>jt`) e inyecta todas las variables del `.env` directamente en el proceso JVM.
   - **Spring Boot Runner en `Snacks.terminal`**: Ejecuta `./mvnw spring-boot:run` o `./gradlew bootRun` en una consola dedicada inyectando tanto las variables del `.env` como el `JAVA_HOME` activo.
4. **Testing, Scaffolding y Spring Initializr**:
   - **Testing**: `rcasia/neotest-java` integrado en `neotest` (`<leader>tr`, `<leader>tt`, `<leader>td`) + runners de JDTLS (`<leader>jt`, `<leader>jT`).
   - **Spring Initializr**: Interfaz TUI con `jkeresman01/spring-initializr.nvim` (`<leader>jI` para configurar dependencias desde `start.spring.io` y `<leader>jG` para generar el proyecto).
   - **Scaffolding & Javadoc**: `java-creator-nvim` con detección automática de estructuras estándar (`src/main/java`) o monorepo (`backend/src/main/java`), y generación de Javadoc con `neogen` (`<leader>cn`).

#### ▶️ Flujo Rápido para Crear, Ejecutar y Depurar un Proyecto Spring Boot (con `.env`)
1. **Crear un proyecto nuevo desde Neovim**: Presiona **`<leader>jI`** (`:SpringInitializr`), selecciona versión de Spring Boot, Java, metadatos y dependencias, y luego presiona **`<leader>jG`** (`:SpringGenerateProject`) para descargarlo en tu directorio actual.
2. **Configurar y verificar variables `.env`**:
   - Presiona **`<leader>jo`** para abrir o crear el archivo `.env` en la raíz del proyecto.
   - Presiona **`<leader>je`** en cualquier momento para inspeccionar qué archivos `.env` y qué variables están siendo detectadas (las claves con `SECRET`, `PASSWORD`, `TOKEN` o `KEY` se muestran enmascaradas).
3. **Arrancar Spring Boot con `.env`**:
   - **Arranque directo**: Presiona **`<leader>jr`** para iniciar `spring-boot:run` o `bootRun` con todas las variables del `.env` inyectadas.
   - **Arranque por perfil**: Presiona **`<leader>jp`** para elegir el perfil activo (`dev`, `local`, `test`, `staging`, `prod` o personalizado); Neovim definirá `SPRING_PROFILES_ACTIVE` y cargará además `.env.<perfil>` si existe.
   - **Control de consola**: Usa **`<leader>js`** para ocultar/mostrar la consola de Spring Boot y **`<leader>jS`** para detener el servidor.
4. **Depurar paso a paso con `.env` (`nvim-dap`)**:
   - Coloca un breakpoint con **`<leader>db`** y presiona **`<leader>jd`** (o **`<leader>dc`**). Neovim descubrirá la clase `@SpringBootApplication`, inyectará las variables del `.env` en la JVM y abrirá `nvim-dap-ui`.

### 🐍 Ecosistema Python Profesional (Backend, APIs y Scripting)
En [lua/plugins/python.lua](file:///home/rmachicm/.config/nvim/lua/plugins/python.lua) y [lua/config/options.lua](file:///home/rmachicm/.config/nvim/lua/config/options.lua), se integra **basedpyright** (tipado estático, *hover* e *inlay hints*) junto con **Ruff** (LSP para diagnósticos/acciones rápidas y `conform.nvim` para `ruff_organize_imports` + `ruff_format`). Además, `nvim-lint` activa **mypy** de forma condicional únicamente cuando el proyecto incluye configuración explícita y un ejecutable en su `.venv`, mientras que `nvim-dap-python` y `neotest-python` quedan listos para trabajar con `debugpy` y `pytest`.

### 🦀 Ecosistema Rust Profesional, Gobernanza de CPU, Runner `.env` y Blindaje Anti-Colisión
En [lua/plugins/rust.lua](file:///home/rmachicm/.config/nvim/lua/plugins/rust.lua), [lua/plugins/colorscheme.lua](file:///home/rmachicm/.config/nvim/lua/plugins/colorscheme.lua), [lua/plugins/ui.lua](file:///home/rmachicm/.config/nvim/lua/plugins/ui.lua) y [lua/config/options.lua](file:///home/rmachicm/.config/nvim/lua/config/options.lua), se calibra el ecosistema Rust sobre especificaciones oficiales de `rust-analyzer 1.96+`, `rustaceanvim`, Cargo, `Snacks.terminal` y `neotest`:
- **Gobernanza de Hilos y Caché**: Desactiva `cachePriming.enable = false` (evita saturar todos los núcleos físicos al abrir el primer `.rs`), acota dinámicamente `numThreads` y `CARGO_BUILD_JOBS` (máx. 4 hilos), eleva `lru.capacity = 256` en RAM y usa exclusivamente Treesitter en `dropbar.nvim` para Rust (0 consultas RPC `documentSymbol` al mover el cursor).
- **Flycheck y Diagnósticos Híbridos en Tiempo Real (con Tests)**: Combina diagnósticos instantáneos en memoria (`diagnostics.experimental.enable = true` + `update_in_insert = true` en los namespaces de `rust-analyzer`, detectando `E0425`/`E0308` mientras escribes) con sincronización silenciosa en disco (`noautocmd lockmarks` sin formatear ni mover el cursor) + `cargo check -p <crate> --all-targets` tras `300 ms` al salir de modo Insertar (`<Esc>`) o `900 ms` de pausa, de modo que el *borrow checker* de `rustc` reporte errores sin necesidad de cambiar de búfer ni ejecutar `:w`. Permite conmutar en caliente a **`cargo clippy --no-deps`** con **`<leader>Rk`**, activar `cargo.features = "all"` con **`<leader>RF`** o cancelar chequeos con **`<leader>Rx`**.
- **Cargo Runner (`Snacks.terminal`, `count = 4`), Motor `.env` / `SQLx` y Cross-Target**: Ejecuta binarios en consola persistente inferior con indicador **`🦀 Cargo`** en Lualine, inyecta automáticamente variables `.env`/`.env.local` en `rust-analyzer`, Runner y `nvim-dap` (`codelldb`), permite conmutar `SQLX_OFFLINE=true` con **`<leader>Rq`** y cambiar el target `rustup` (Linux / Windows MSVC / Wasm) con **`<leader>Rt`**.
- **Blindaje Integral (`rustup` + `liblldb` + `blink.cmp` + `Cargo.toml`)**: Fusiona capacidades experimentales de `rustaceanvim` con `blink.cmp` y `debugSingle`, blinda `codelldb` frente a `mason-nvim-dap` para conservar *pretty-printers* de tipos Rust (`liblldb`), resuelve el shim nativo de `rustup` en `~0.01 ms` con `--log-file` y unifica `K` inteligente en `.rs` y `Cargo.toml` sin colisionar con `<leader>cR` (*Rename File*) ni `<leader>dr` (*DAP REPL*).

#### ▶️ Flujo Rápido para Ejecutar un Proyecto Rust
1. **Ejecutar binario o ejemplo (`Cargo Runnables`)**: Presiona **`<leader>Rr`** dentro de cualquier archivo `.rs` para elegir qué binario/ejemplo correr en el **Cargo Runner** (con `.env` inyectado e indicador `🦀 Cargo` en Lualine), **`<leader>Rl`** para repetir la última ejecución y **`<leader>RT`** / **`<leader>RS`** para alternar o detener la consola.
2. **Hover interactivo y CodeLens**: Pulsa **`K`** sobre una función/tipo para abrir acciones interactivas (o selecciona una expresión en Visual + **`K`** para ver su tipo inferido), o usa **`<leader>cc`** para CodeLens.
3. **Ejecutar tests y doctests sin salir del código**: Presiona **`<leader>tr`** sobre una función `#[test]` para correr ese test, **`<leader>tt`** para todo el archivo, **`<leader>ts`** para abrir el panel lateral de resultados (`neotest`), o **`<leader>Rn`** para correr tests y *doctests* de Cargo.
4. **Depurar paso a paso (DAP + CodeLLDB + `.env`)**:
   - **Paso 1 (Breakpoints)**: Coloca el cursor en la línea donde quieras detenerte y presiona **`<leader>db`** (o **`<leader>dB`** para un breakpoint condicional, ej. `x > 10`).
   - **Paso 2 (Iniciar Debug)**:
     - Para depurar el binario principal o ejemplo: presiona **`<leader>Rb`** (`RustLsp debuggables`) y elige el target (usa **`<leader>RL`** para repetir la última sesión sin menú).
     - Para depurar un `#[test]` específico: coloca el cursor dentro del test y presiona **`<leader>td`**.
   - **Paso 3 (Navegar y evaluar en vivo)**: Se abrirá automáticamente `nvim-dap-ui` con variables `.env` cargadas, *pretty-printers* nativos de Rust (`liblldb`) y valores en línea (*virtual text*). Usa **`<leader>dO`** (*Step Over*), **`<leader>di`** (*Step Into*), **`<leader>do`** (*Step Out*), **`<leader>dc`** (*Continue*), **`<leader>de`** (evaluar expresión) y **`<leader>dq`** (terminar y cerrar UI).

### 🎨 Cohesión Visual de la Interfaz y Estabilidad de Terminales
En [lua/plugins/ui.lua](file:///home/rmachicm/.config/nvim/lua/plugins/ui.lua), [lua/plugins/colorscheme.lua](file:///home/rmachicm/.config/nvim/lua/plugins/colorscheme.lua), [lua/plugins/lualine.lua](file:///home/rmachicm/.config/nvim/lua/plugins/lualine.lua) y [lua/plugins/antigravity.lua](file:///home/rmachicm/.config/nvim/lua/plugins/antigravity.lua):
- **Tema `solarized-osaka.nvim` + Transparencia y Bordes Redondeados Unificados**: Menús de `blink.cmp`, documentación hover y paleta de comandos de `noice.nvim`, diagnósticos flotantes y panel compacto `which-key.nvim` (`preset = "helix"`) con bordes redondeados armónicos en tonos Solarized (`cyan`/`yellow`).
- **Barra Superior (`bufferline.nvim` + `dropbar.nvim`) y Barra de Estado (`lualine.nvim`)**: Encabezados alineados sobre el explorador lateral, *breadcrumbs* interactivos de código (`<leader>ub`) y barra Lualine estilo píldora (`` / ``) con indicadores dinámicos para **Antigravity (`🚀`)**, **Kiro (`🤖`)** y **Spring Boot (`🍃`)**.
- **Sesión Persistente Anclada en Antigravity (`agy`)**: Ancla la raíz del proyecto (`session_root`) y conmuta en caliente entre vista flotante (`<leader>ag`) y *split* lateral (`<leader>av`) reutilizando siempre el mismo proceso PTY sin abrir instancias duplicadas.

### 🔍 Snacks Picker, Explorer y Dashboard Personalizado
En [lua/plugins/snacks.lua](file:///home/rmachicm/.config/nvim/lua/plugins/snacks.lua):
- **Explorador lateral (`<leader>e`)**: Oculta archivos ignorados por defecto pero mantiene una lista blanca (`include`) que muestra siempre dotfiles esenciales de configuración como **`.env*`**, `.cargo`, `.github`, `.gitignore` y `.dockerignore`.
- **Buscador de archivos (`<leader><space>`)**: Muestra dotfiles (`hidden = true`) excluyendo directorios de caché, entornos virtuales y artefactos de compilación o metadatos de IDE (`target`, `build`, `.gradle`, `.settings`, `.classpath`, `.project`, `.factorypath`, `node_modules`, `.venv`).
- **Dashboard**: Pantalla de bienvenida personalizada con arte ASCII y accesos directos a **Antigravity (`a`)** y **Kiro (`k`)**.

---

## 🛠️ Cómo Agregar o Modificar Plugins

Cada nuevo archivo dentro de `lua/plugins/` es cargado automáticamente por `lazy.nvim`.

Para añadir un plugin nuevo, crea un archivo en `lua/plugins/nombre-plugin.lua`:
```lua
return {
  {
    "autor/repositorio-plugin",
    event = "VeryLazy",
    opts = {
      -- opciones de configuración
    },
  },
}
```
