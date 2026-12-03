import Foundation
import CoreGraphics

// MARK: - Air Gesture: mouse virtual mais firme (02/12/2026, pedido dela)
//
// Lógica pura (sem câmera, sem AppKit), testada em `Tests/run-gesture-tests.sh`. Junta num lugar só os números
// do mouse virtual e acrescenta: clique por PERMANÊNCIA (dedo parado ~1,5 s em cima de um ícone/botão = clique simples,
// pedido dela: "deixo o dedo em cima do ícone do WhatsApp um segundo e meio e já abre"), freio do cursor quando a pinça
// vai fechando (acertar botões de 12 pt), contagem nativa de cliques (1, 2, 3 dentro do intervalo de clique duplo do
// macOS), folga de 10 pt antes de a pinça virar arrasto e tolerância a 2 quadros sem mão.

/// Ponto da mão que guia o cursor.
enum CursorAnchor: String, Sendable {
    /// Base do indicador: não anda quando o dedo dobra para clicar/pinçar (padrão de 02/12/2026 até a noite;
    /// volta com `NOAHGestureAnchorTip = NO`).
    case indexMCP
    /// Ponta do indicador (padrão, pedido dela 02/12/2026 à noite).
    case indexTip
}

/// Todos os números ajustáveis do mouse virtual. Padrões calibrados; os que ela pode querer mexer sem build têm
/// chave no `defaults` (ver `fromDefaults`).
/// Como a mão vira cursor (02/12/2026).
enum CursorMappingMode: String, Sendable {
    case relativeTrackpad = "relativo"
    case absolute = "absoluto"
}

struct VirtualMouseConfig: Sendable {
    // Captura / Vision
    /// Largura máxima do quadro entregue ao Vision (o formato da câmera NÃO muda: a saída é reduzida). Menos pixels =
    /// menos latência por quadro.
    var visionMaxWidth: Int = 960
    /// MODO ECONOMIA / BAIXO AQUECIMENTO (02/12/2026, pedido dela; chave `NOAHGestureEconomy`, padrão desligado):
    /// sem mão por `economyIdleAfter` s (chave `NOAHGestureEconomyIdle`, 1–30) o Vision lê só `economyIdleRate`/s e
    /// volta na hora quando a mão aparece; imagem do Vision com no máximo 640 px. O formato da câmera (preset `.high`,
    /// compartilhada com a live) NÃO muda. Largura normal: chave `NOAHGestureVisionWidth` (480/640/960/1280).
    var economy = false
    var economyIdleAfter: TimeInterval = 3
    var economyIdleRate: Double = 8
    var economyVisionWidth = 640
    /// Largura que o Vision recebe de fato.
    var effectiveVisionWidth: Int { economy ? min(visionMaxWidth, economyVisionWidth) : visionMaxWidth }
    /// Quadros por segundo da câmera (02/12/2026, pedido dela: "live tracking em 60 fps … sem delay"; antes ~30 pedidos e
    /// ~16 lidos). Standby lê a metade. Os gestos contados em quadros escalam com a taxa medida (`frameScale`).
    /// Chave `NOAHGestureCameraFPS` (15–60).
    var cameraFPS: Int = 60
    /// Passo do meio do quadro (`CursorSubStep`, 02/12/2026): cursor a ~60 Hz sobre a câmera de 30 fps. Chave
    /// `NOAHGestureSubStep`.
    var subStep = true
    /// Eixo Z virtual (`DepthGestureDetector`, 02/12/2026): punho + afastar = ⌘M. Chave `NOAHGestureDepth`.
    var depthGestures = true
    /// Zoom com as duas mãos (`TwoHandZoom`, 02/12/2026, ideia dela): o ÚNICO zoom desde 03/12/2026 (pedido dela; o de
    /// abrir/fechar os dedos e o da pinça para a frente/trás conflitavam e saíram). Chave `NOAHGestureTwoHandZoom`.
    var twoHandZoom = true
    /// Palma virada (`PalmFacingDetector`, 03/12/2026, pedido dela): dorso da mão para a câmera (palma virada para ela) =
    /// não interfere em nada; palma para o computador = prestando atenção. Chave `NOAHGesturePalmGate`.
    var palmGate = true
    /// Pinça fechada/arrastando aguenta este tempo sem mão antes de soltar (03/12/2026: aba do Chrome para fora; o
    /// puxão rápido perde a mão por alguns quadros). Simulação em `GestureTuneDragTasks.swift`.
    var pinchMissingGrace: TimeInterval = 0.5
    /// Palma aberta parada 0,8 s = F3 / Mostrar Mesa (`PalmHoldShortcut`, 02/12/2026). Chave `NOAHGesturePalmF3`.
    var palmShowDesktop = true
    /// Agarrar e sair rápido = ⌘M (`FistAwayDetector`, 02/12/2026). Chave `NOAHGestureFistAway`.
    var fistAwayFast = true
    /// Aprendizado do dia a dia dos 11 nós (`NodeLearner`). Chave `NOAHGestureLearn`.
    var learnDaily = true
    /// É gesto × vida normal (`GestureIntentModel`): abaixo de `intentGateLevel` a mão é ignorada. Chave
    /// `NOAHGestureIntentGate` (Bool) e `NOAHGestureIntentLevel` (0,05–0,6).
    var intentGate = true
    var intentGateLevel = 0.25
    /// Teto do passo do cursor relativo por quadro de 1/30 s (pt; 0 = sem teto). 02/12/2026, saltos de ~970 pt no
    /// teste ao vivo. Chave `NOAHGestureMaxStep`.
    var maxCursorStep: CGFloat = 300
    /// Mão de apoio modificadora (`SupportHandModifiers`, 02/12/2026): pinça = precisão, palma = ⌘, punho = trava.
    /// Chave `NOAHGestureLeftModifiers`.
    var supportHandModifiers = true
    /// Confiança mínima da mão inteira e de cada junta (0,15 por junta veio do 1º teste real: 0,3 perdia 38% das leituras).
    var observationMinConfidence: Float = 0.4
    var jointMinConfidence: Float = 0.15
    /// Quadros seguidos sem mão (ou mão não apontada) que são ignorados mantendo o último estado (pinça, arrasto, rolagem).
    var missedFramesTolerance = 2

    // Cursor
    /// PONTA do indicador desde 02/12/2026 à noite (pedido dela: "a ponta do indicador que vai mover o mouse").
    var anchor: CursorAnchor = .indexTip
    /// Pontos de tela por palma (ganho do cursor relativo). A calibração grava `NOAHGestureGain`.
    var cursorGain: CGFloat = 700
    /// Perto dos botões da janela, a pinça escolhe o botão pelo dedo (`NOAHGestureWindowButtons = NO` desliga).
    var windowButtonsEnabled = true
    /// Pinça no canto da janela + arrastar = redimensionar (03/12/2026; `NOAHGestureWindowCornerResize = NO` desliga).
    var windowCornerResizeEnabled = true
    /// 02/12/2026, 100 mil alcances simulados: corte 0,6 → 1,40 Hz (menos atraso) e beta 0,012 → 0,0084 (o tremor da
    /// leitura não abre o filtro à toa) — tremor parado 2,7 → 1,9 pt.
    /// Beta 0,0084 → 0,015 (02/12/2026, pedido dela com a curva balística: resposta imediata na arrancada rápida; o
    /// filtro abre mais cedo quando o cursor acelera, parado continua 1,40 Hz).
    var filterMinCutoff: Double = 1.40
    var filterBeta: Double = 0.015
    var filterDCutoff: Double = 1.0
    /// Zona morta (pt) só quando o cursor está quase parado (abaixo de `deadbandMaxSpeed` pt/s).
    var deadbandRadius: CGFloat = 1.9
    var deadbandMaxSpeed: CGFloat = 133

    // Freio de intenção de clique
    /// Distância polegar→indicador (em palmas) a partir da qual o cursor começa a desacelerar.
    var brakeStart: CGFloat = 0.55
    /// Ganho mínimo com a pinça quase fechada.
    var brakeMinScale: CGFloat = 0.35

    // Pinça
    /// Entrada/saída da pinça (palmas). Medidas na calibração (fechada + 0,04 / entrada + 0,08):
    /// `NOAHGesturePinchOn` / `NOAHGesturePinchOff`.
    var pinchOn: CGFloat = HandGestureClassifier.pinchOn
    var pinchOff: CGFloat = HandGestureClassifier.pinchOff
    /// Quadros seguidos abaixo do limiar para a pinça contar (debounce).
    /// 3 quadros (02/12/2026, simulação de 10 mil usos com o ruído do log: 2 = 0,14 clique falso/min, 3 = 0,01, e pega 99,7%).
    var pinchConfirmFrames = 3
    /// Deslocamento (pt) com a pinça fechada antes de o cursor sair do lugar / virar arrasto.
    /// 10 → 20 pt (02/12/2026, simulação do dia a dia): com "pinça parada = clique", segurar um pouco mais e tremer 10 pt
    /// virava arrasto do link; o arrasto de verdade passa dos 20 pt logo.
    var dragSlop: CGFloat = 20

    // Rolagem em círculo
    /// Sentido da volta que DESCE a página: −1 = horário (padrão, como uma roda), +1 = anti-horário. A calibração
    /// aprende (`NOAHGestureCircleDownSign`).
    var circleDownSign: CGFloat = -1
    /// Pixels de rolagem por radiano girado.
    var circlePixelsPerRadian: CGFloat = 260
    /// Gestos de 4 dedos (Etapa 4 do treino, 02/12/2026), calibrados pelas repetições dela:
    /// distância mínima (palmas, ~70% da amplitude confortável), velocidade mínima (palmas/s; 0 = sem exigência),
    /// pausa depois do disparo (s) e quanto tempo a pinça fica travada depois de um gesto de 4 dedos (s).
    var fourFingerMinDistance: CGFloat = 0.52
    /// 5,0 palmas/s e distância 0,52 sem calibrar (02/12/2026, 10ª parte: simulação com pessoas diferentes — 3,5/0,85
    /// davam 0,31 falso/min e pega 72%; 5,0/0,52 dão ≤ 0,05 falso/min e pega ~61%). A calibração mede a dela, piso 2.
    var fourFingerMinVelocity: CGFloat = 5.0
    var fourFingerCooldown: TimeInterval = 0.70
    var fourFingerPinchBlock: TimeInterval = 0.35
    /// Mira ABSOLUTA aprendida na calibração (nil = cursor relativo, o jeito de 01/12). Só vale com
    /// `cursorMode == .absolute` (desde 02/12/2026 o padrão é o trackpad relativo; o mapa continua guardado).
    var absoluteMap: AbsolutePointerMap?

    // MARK: Modo Trackpad Relativo + curva balística (02/12/2026, pedido dela)
    /// `.relativeTrackpad` (padrão) ou `.absolute` (mira aprendida na calibração). Chave `NOAHGestureCursorMode`
    /// ("relativo" / "absoluto"); o menu do ícone da mão troca.
    var cursorMode: CursorMappingMode = .relativeTrackpad
    /// Curva balística do `RelativeCursorMapper`: fator = baseGain + (máx − base) · min(1, v / velRef)^expoente.
    /// Chaves `NOAHGestureBaseGain`, `NOAHGestureMaxAccel`, `NOAHGestureAccelExponent`, `NOAHGestureAccelSpeed`.
    var baseGain: CGFloat = 1.0
    var maxAccelerationGain: CGFloat = 4.2
    var accelerationExponent: CGFloat = 1.6
    /// Palmas/s em que a curva chega no máximo.
    var accelerationSpeedRef: CGFloat = 14
    /// Rampa do meio suave da curva (0…1, `BallisticCurve`; 02/12/2026). Chave `NOAHGestureAccelSoftness`.
    var accelerationSoftness: CGFloat = CGFloat(BallisticCurve.defaultSoftness)
    /// Zona morta em repouso (palmas) antes do filtro: o tremor não move o cursor; o movimento lento soma até passar.
    var restDeadzone: CGFloat = 0.012
    /// Embreagem: mão FECHADA (punho) por `clutchHold` s solta o cursor da mão para reposicioná-la; ao voltar a apontar,
    /// o 1º quadro da transição é descartado. Enquanto o punho não confirma, o caminho fica guardado e é devolvido se
    /// era só um quadro mal lido (dedo apontado para a câmera sai "punho"). `NOAHGestureClutch = NO` desliga.
    var clutchEnabled = true
    /// Cursor RELATIVO pelo núcleo `AirGestureEngine` (02/12/2026, "Sim, ligar o motor"): filtro adaptativo em palmas,
    /// trava de repouso, mergulho pré-pinça amortecido, régua por tempo, todas as telas. Pinça, seleção, botões,
    /// permanência e toque no ar continuam os do rastreador. `NOAHGestureEngine = NO` volta ao `RelativeCursorMapper`.
    var engineCursor = true
    var clutchHold: TimeInterval = 0.25

    // Clique por permanência — DESLIGADO desde 02/12/2026 (pedido dela: "vamos tirar o clique por permanência; ter
    // que ficar segurando em cima de alguma coisa para abrir"); o clique é a pinça. `NOAHGestureDwell = YES` religa.
    var dwellEnabled = false
    /// 0,8 s (escolha dela, 02/12/2026; era 1,5 s).
    var dwellTime: TimeInterval = 0.8
    /// Só conta em cima de coisa clicável (botão, link, ícone do Dock, menu, aba, campo…), lida pelo AX. Área vazia =
    /// sem anel, sem clique (pedido dela). `NOAHGestureDwellAnywhere = YES` volta a valer em qualquer lugar.
    var dwellOnlyClickable = true
    /// Raio (pt) em que o cursor pode tremer e ainda contar como parado.
    var dwellRadius: CGFloat = 14
    /// Quanto o cursor tem que andar (pt) depois de um clique (ou de assumir) para armar de novo.
    /// 40 → 100 (02/12/2026, teste ao vivo: 3 permanências em 6 s em cima de uma foto do Facebook).
    var dwellRearm: CGFloat = 100
    /// Intervalo mínimo entre dois cliques por permanência (s). 02/12/2026, mesmo teste.
    var dwellCooldown: TimeInterval = 3

    // MARK: Ajuste por simulação de pessoas diferentes (02/12/2026, Tests/GestureTuneAll.swift, SIM_MODE=tune)
    /// Cursor relativo (sem mira): fator lento/rápido e aceleração do `RelativeCursorMapper`.
    var relMinFactor: CGFloat = 0.93
    /// 1,38 → 2,5 (02/12/2026, ela: "demora muito para chegar na borda"): só a mão RÁPIDA passa de 1,38 (aceleração
    /// igual); na simulação a 60 fps, mesmo acerto que 1,38 e o puxão rápido cruza a tela.
    var relMaxFactor: CGFloat = 2.5
    var relAccel: CGFloat = 0.058
    /// Multiplica a velocidade calibrada (`cursorGain`) no cursor relativo. 02/12/2026, 12ª parte (ela: "chegar na
    /// borda sem ter que mexer tanto o dedo"): a calibração dela ficou no piso (400) e o canto pedia ~3 palmas de mão.
    /// 1,3 → 1,4 (02/12/2026, mesma queixa): mão 5% menos andada; acerto 23,4% → 21,6% na simulação.
    var relGainBoost: CGFloat = 1.4
    /// Rolagem pela direção dos 2 dedos (true, padrão desde 02/12/2026 a pedido dela) ou pelo deslocamento da mão
    /// (false, `LineScrollController`). `NOAHGestureScrollTilt = NO` volta ao jeito antigo.
    /// Pinça: andou mais que `dragSlop × dragCancelFactor` antes de `dragMinHold` s = "pinça varrendo", descartada
    /// (02/12/2026: 4× e 0,3 s fixos no código; agora escolhidos pela simulação de uso do dia a dia).
    var dragCancelFactor: CGFloat = 4
    var dragMinHold: TimeInterval = 0.3
    /// Pinça segurada parada por este tempo vira arrasto (botão apertado); soltar sem andar = clique longo.
    var pinchHoldDrag: TimeInterval = 0.35
    /// Pinça parada e solta = clique (sem arrasto pelo tempo; arrasto só quando a mão anda além da folga).
    var pinchLongClick = true
    /// Pausa depois de cada clique/arrasto em que nenhuma pinça nova começa (era 0,4 s fixo: dois cliques seguidos para
    /// abrir arquivo nunca davam clique duplo).
    var pinchRestAfter: TimeInterval = 0.25
    /// "Pinça varrendo" só se a mão JÁ vinha rápida (pt/s do cursor nos 0,15 s antes de fechar): a mão parada que pinça e
    /// logo arrasta é arrasto de verdade (0 = como antes, sempre).
    var sweepSpeed: CGFloat = 400
    /// Clique duplo: distância máxima entre os dois cliques (pt; era 6) e pinçar 2× e segurar = selecionar.
    var doubleClickRadius: CGFloat = 12
    var doublePinchSelect = true
    /// Pinça SIMPLES sobre texto (02/12/2026, pedido dela): com o cursor em cima de texto (onde o Mac mostra o cursor de
    /// texto), a pinça já aperta o botão — andar com a pinça seleciona, soltar parado é clique. `NOAHGestureTextPinch = NO`
    /// volta a exigir pinçar 2× e segurar.
    var textPinchSelect = true
    /// FREIO PERTO DE BOTÃO (02/12/2026, pedido dela): perto de OK/Cancelar/Salvar, caixa de seleção, campo de texto,
    /// botão de fechar e dentro de caixa de diálogo o cursor anda mais devagar (seleção fina). Mão rápida atravessando
    /// a tela não freia. `NOAHGestureTargetBrake = NO` desliga.
    var targetBrake = true
    /// Mão principal (02/12/2026, ela é destra): 1 direita (padrão), -1 esquerda, 0 nenhuma. `NOAHGestureMainHand`
    /// "direita"/"esquerda"/"nenhuma". A outra só controla com a principal fora da imagem.
    var mainHand: Int = 1
    /// Trava antiga: Air Gesture desligado durante a live e com o app Câmera & Gravação aberto. Desabilitada a pedido
    /// dela (02/12/2026). `NOAHGesturePauseLive = YES` volta a travar.
    var pauseDuringLiveAndCamera = false
    /// Janela do 2º aperto, contada do clique até o polegar COMEÇAR a chegar de novo (abrir e fechar os dedos duas vezes
    /// leva mais que os 0,5 s do Mac; o app manda a contagem 2 explícita, então o Mac aceita).
    var doublePinchWindow: TimeInterval = 0.8
    /// 2ª pinça precisa ficar SEGURADA isto para virar seleção (02/12/2026: soltar rápido = clique comum).
    var doublePinchHold: TimeInterval = 0.35
    /// Pinça fechada e o polegar já se afastando (abrindo para soltar): o cursor SEGURA parado. Sem isso, o dedo
    /// desdobrando puxava o cursor ~40 pt bem na hora de soltar: o clique virava arrasto do link (vídeo do YouTube não
    /// abria) e o fim da seleção pulava (simulação do dia a dia, 02/12/2026).
    var pinchHoldWhileOpening = true
    /// Cursor RELATIVO: ao fechar a pinça, o cursor volta para onde estava este tempo antes (s; 0 = desligado). Os dedos
    /// fechando arrastavam o cursor para fora de botões pequenos (simulação do dia a dia: ~14% dos cliques no botão do
    /// Facebook caíam do lado). Só volta até 60 pt.
    var relPinchRewind: TimeInterval = 0
    /// Melhor que o tempo fixo: volta para onde o cursor estava quando o polegar COMEÇOU a chegar (pinça abaixo de
    /// `brakeStart`) — o fim da mira dela. A confirmação da pinça leva 3 quadros (0,2–0,3 s a 12–15 quadros/s).
    var relRewindToClosing = true
    var scrollTilt = true
    /// Escolhidos por 150 mil rolagens simuladas (Tests/GestureTuneEveryday.swift, SIM_ONLY=inclina).
    var tiltDead: CGFloat = 0.24
    var tiltGain: CGFloat = 960
    var tiltExponent: CGFloat = 2.35
    var tiltMaxSpeed: CGFloat = 8000
    var tiltSmoothing: TimeInterval = 0
    var tiltEngage: TimeInterval = 0.18
    var tiltRelease: CGFloat = 0.44
    /// Rolagem pelo ÂNGULO dos 2 dedos (02/12/2026, pedido dela: "2 dedos apontados para o lado … se vou para cima
    /// sobe um pouquinho, se desço desce um pouquinho; controlo com a inclinação do dedo"; e "está indo muito rápido, não
    /// consigo acompanhar o feed"). Inclinação = seno do ângulo com a horizontal (−1…1): dedos DE LADO = parado, sem
    /// "meio" aprendido. Zona ±15°, devagar no começo, máximo ~1000 px/s (antes até 8000). Chave
    /// `NOAHGestureScrollAngle` (NO = volta à inclinação em palmas). Velocidade: `NOAHGestureScrollAngleGain`.
    var scrollAngle = true
    /// Quanto a pose de 2 dedos pode piscar sem parar a rolagem (s). 0,1 → 0,3 (02/12/2026, log dela: apontando os
    /// dedos para BAIXO a pose piscava e a mão "deitava", e a rolagem para baixo nunca chegava a começar).
    var scrollPoseGrace: TimeInterval = 0.3
    /// Rolagem em andamento (ou começando) segura a mão mesmo "deitada" (dedos para baixo) por este tempo (s).
    var scrollKeepsEngaged: TimeInterval = 0.6
    /// Pinça de 3 dedos = botão direito (pedido dela, 02/12/2026). `NOAHGestureTripleRight = NO` volta ao clique duplo.
    var tripleRightClick = true
    /// Pinça COMEÇANDO a fechar trava o cursor (pedido dela, 02/12/2026: "o ponteiro fica só para navegação").
    /// `NOAHGesturePinchLock = NO` desliga.
    var pinchCloseLock = true
    /// Ímã do Dock (sobe/desce = próximo ícone) e dos botões da janela (esquerda/direita = próximo botão).
    /// `NOAHGestureDockSnap` / `NOAHGestureButtonSnap = NO` desligam.
    var dockSnap = true
    var buttonSnap = true
    /// Ímã em QUALQUER fileira da interface (lista item por item, ícones de barra de ferramentas/painel), deslizando
    /// de um para o outro. `NOAHGestureUISnap = NO` desliga.
    var uiSnap = true
    /// Ímã da janela: 4 cantos + meio de cada lado (redimensionar) + meio da barra de cima (arrastar), 02/12/2026.
    /// `NOAHGestureWindowSnap = NO` desliga.
    var windowHandleSnap = true
    /// Mão RÁPIDA (cursor acima disto, pt/s) atravessa os ímãs sem prender — para chegar na barra de controles do Music,
    /// no Dock etc. passando por cima de listas (02/12/2026, teste dela). Devagar, o ímã volta.
    var snapPassSpeed: CGFloat = 1400
    /// Detector de presença (02/12/2026, pedido dela): ninguém na frente = rastreio da mão parado, só conferência de
    /// rosto/tronco 1×/s; depois de mais `presenceDeepAfter` s a câmera fecha e só abre de vez em quando para conferir.
    /// `NOAHGesturePresence = NO` desliga; `NOAHGesturePresenceAfter` (10–600 s) muda o tempo até "ausente".
    /// Mão andando no sentido da rolagem acelera (o ângulo parado continua o modo leitura). `NOAHGestureScrollBoost = NO`.
    var scrollHandBoost = true
    /// Avisos do Air Gesture na tela (pílula). Desligados por padrão (pedido dela, 02/12/2026). `NOAHGestureNotices = YES`.
    var showNotices = false
    var presenceDetect = true
    var presenceAbsentAfter: TimeInterval = 30
    var presenceDeepAfter: TimeInterval = 120
    var angleDead: CGFloat = 0.26
    var angleGain: CGFloat = 1100
    var angleExponent: CGFloat = 1.6
    var angleMaxSpeed: CGFloat = 1000
    var angleSmoothing: TimeInterval = 0.15
    /// Mira absoluta: régua LENTA da direção do dedo (fração por quadro) e direção seguindo o dedo no arrasto.
    var aimRulerRate: CGFloat = 0.0084
    var aimFollowsDrag = true
    /// Mira absoluta (simulação de 8 mil pessoas, 02/12/2026): esticar em volta do meio, mira fina (fração devagar,
    /// velocidade em que vira mira inteira, puxão para o ponto absoluto), volta da pinça, filtro e zona morta próprios.
    var aimStretch: CGFloat = 1.176
    var aimFineK: CGFloat = 0.564
    var aimFineSpeed: CGFloat = 1086
    var aimPull: CGFloat = 12
    var aimFreezeBack: TimeInterval = 0.077
    var aimMinCutoff: Double = 0.703
    var aimBeta: Double = 0.00887
    var aimDeadband: CGFloat = 4.7
    var aimDeadbandMaxSpeed: CGFloat = 139
    /// Quadros abertos seguidos para o arrasto (seleção de texto) soltar.
    var pinchReleaseFrames = 3
    /// 4 dedos: tempo que a mão pode ficar baixada antes de a passada valer.
    var fourFingerLowerDelay: TimeInterval = 0.33
    /// Rolagem em linha (`LineScrollController`).
    var scrollDead: CGFloat = 0.175
    var scrollGain: CGFloat = 1675
    var scrollExponent: CGFloat = 1
    var scrollSmoothing: TimeInterval = 0
    var scrollGrace: TimeInterval = 0.07
    var scrollStableRuler = false
    /// Voltar/avançar e círculo: posição dos dedos dividida pela régua estável (não pela palma do quadro).
    var twoFingerStableRuler = true
    var twoFingerFromEntry = true
    var sideSwipeDistance: CGFloat = 1.4
    var sideSwipeDominance: CGFloat = 2.14
    var sideSwipeWindow: TimeInterval = 0.51
    var sideSwipeReturnGuard: TimeInterval = 2.0
    var circleMinRadius: CGFloat = 0.165
    var circleEngageAngle: CGFloat = 2.04
    var circleWindow: TimeInterval = 0.89
    /// Toque no ar (vai e volta).
    var airTapShrink: CGFloat = 0.30
    var airTapConfirmFrames = 3
    var airTapBaseSpread: CGFloat = 0.20
    var airTapReturnWithin: TimeInterval = 0.49
    /// Quadro com pose "outra" até este tempo depois do último "apontando" segue no toque (03/12/2026: o indicador
    /// avançando para a câmera encurta na imagem e a pose deixa de ser "apontando" NO MEIO do toque).
    var airTapPoseGrace: TimeInterval = 0.5

    init() {}

    /// Padrões + chaves do `defaults` (`com.zoedrew.noah`):
    /// `NOAHGestureDwell` (Bool, liga/desliga o clique por permanência), `NOAHGestureDwellSeconds` (Double),
    /// `NOAHGestureAnchorTip` (Bool, volta a guiar pela ponta do indicador), `NOAHGestureGain` e `NOAHGestureDwellRadius`
    /// (gravados pela calibração), `NOAHGestureWindowButtons` (Bool, botões da janela por dedo).
    static func fromDefaults(_ d: UserDefaults = .standard) -> VirtualMouseConfig {
        var c = VirtualMouseConfig()
        if let on = d.object(forKey: "NOAHGestureDwell") as? Bool { c.dwellEnabled = on }
        if let on = d.object(forKey: "NOAHGestureScrollTilt") as? Bool { c.scrollTilt = on }
        if let on = d.object(forKey: "NOAHGestureScrollAngle") as? Bool { c.scrollAngle = on }
        if let on = d.object(forKey: "NOAHGestureTripleRight") as? Bool { c.tripleRightClick = on }
        if let on = d.object(forKey: "NOAHGesturePinchLock") as? Bool { c.pinchCloseLock = on }
        if let on = d.object(forKey: "NOAHGestureDockSnap") as? Bool { c.dockSnap = on }
        if let on = d.object(forKey: "NOAHGestureButtonSnap") as? Bool { c.buttonSnap = on }
        if let on = d.object(forKey: "NOAHGestureUISnap") as? Bool { c.uiSnap = on }
        if let on = d.object(forKey: "NOAHGestureWindowSnap") as? Bool { c.windowHandleSnap = on }
        if let on = d.object(forKey: "NOAHGesturePresence") as? Bool { c.presenceDetect = on }
        if let on = d.object(forKey: "NOAHGestureScrollBoost") as? Bool { c.scrollHandBoost = on }
        if let on = d.object(forKey: "NOAHGestureNotices") as? Bool { c.showNotices = on }
        if let v = d.object(forKey: "NOAHGesturePresenceAfter") as? Double, v >= 10, v <= 600 { c.presenceAbsentAfter = v }
        if let g = d.object(forKey: "NOAHGestureScrollAngleGain") as? Double, g >= 200, g <= 5000 { c.angleGain = CGFloat(g) }
        if let f = d.object(forKey: "NOAHGestureCameraFPS") as? Int, f >= 15, f <= 60 { c.cameraFPS = f }
        if let on = d.object(forKey: "NOAHGestureSubStep") as? Bool { c.subStep = on }
        if let on = d.object(forKey: "NOAHGestureDepth") as? Bool { c.depthGestures = on }
        if let on = d.object(forKey: "NOAHGestureTwoHandZoom") as? Bool { c.twoHandZoom = on }
        if let on = d.object(forKey: "NOAHGesturePalmGate") as? Bool { c.palmGate = on }
        if let on = d.object(forKey: "NOAHGesturePalmF3") as? Bool { c.palmShowDesktop = on }
        if let on = d.object(forKey: "NOAHGestureFistAway") as? Bool { c.fistAwayFast = on }
        if let on = d.object(forKey: "NOAHGestureLearn") as? Bool { c.learnDaily = on }
        if let on = d.object(forKey: "NOAHGestureIntentGate") as? Bool { c.intentGate = on }
        if let v = d.object(forKey: "NOAHGestureIntentLevel") as? Double, v >= 0.05, v <= 0.6 { c.intentGateLevel = v }
        if let m = d.object(forKey: "NOAHGestureMaxStep") as? Double, m >= 0, m <= 2000 { c.maxCursorStep = CGFloat(m) }
        if let on = d.object(forKey: "NOAHGestureEconomy") as? Bool { c.economy = on }
        if let s = d.object(forKey: "NOAHGestureEconomyIdle") as? Double, s >= 1, s <= 30 { c.economyIdleAfter = s }
        if let w = d.object(forKey: "NOAHGestureVisionWidth") as? Int, [480, 640, 960, 1280].contains(w) { c.visionMaxWidth = w }
        if let on = d.object(forKey: "NOAHGestureLeftModifiers") as? Bool { c.supportHandModifiers = on }
        if let s = d.object(forKey: "NOAHGestureDwellSeconds") as? Double, s >= 0.5, s <= 5 { c.dwellTime = s }
        if let tip = d.object(forKey: "NOAHGestureAnchorTip") as? Bool { c.anchor = tip ? .indexTip : .indexMCP }
        if let g = d.object(forKey: "NOAHGestureGain") as? Double, g >= 300, g <= 2000 { c.cursorGain = CGFloat(g) }
        if let r = d.object(forKey: "NOAHGestureDwellRadius") as? Double, r >= 6, r <= 40 { c.dwellRadius = CGFloat(r) }
        if let w = d.object(forKey: "NOAHGestureWindowButtons") as? Bool { c.windowButtonsEnabled = w }
        if let w = d.object(forKey: "NOAHGestureWindowCornerResize") as? Bool { c.windowCornerResizeEnabled = w }
        if d.bool(forKey: "NOAHGestureDwellAnywhere") { c.dwellOnlyClickable = false }
        if let s = d.object(forKey: "NOAHGestureCircleDownSign") as? Int, s != 0 { c.circleDownSign = s > 0 ? 1 : -1 }
        if let v = d.object(forKey: "NOAHGestureMinCutoff") as? Double, v >= 0.1, v <= 3 { c.filterMinCutoff = v }
        if let v = d.object(forKey: "NOAHGestureBeta") as? Double, v >= 0.001, v <= 0.2 { c.filterBeta = v }
        if let v = d.object(forKey: "NOAHGestureDeadzone") as? Double, v >= 0.5, v <= 5 { c.deadbandRadius = CGFloat(v) }
        if let v = d.object(forKey: "NOAHGestureDragSlop") as? Double, v >= 4, v <= 20 { c.dragSlop = CGFloat(v) }
        if let on = d.object(forKey: "NOAHGesturePinchOn") as? Double, let off = d.object(forKey: "NOAHGesturePinchOff") as? Double,
           on >= 0.18, on <= 0.34, off >= on + 0.05, off <= 0.5 {   // < 0,18 = catraca antiga da calibração (02/12)
            c.pinchOn = CGFloat(on); c.pinchOff = CGFloat(off)
        }
        // 02/12/2026: o padrão é o trackpad relativo; a mira absoluta só com o modo escolhido no menu.
        c.cursorMode = (d.string(forKey: "NOAHGestureCursorMode") == CursorMappingMode.absolute.rawValue) ? .absolute : .relativeTrackpad
        if c.cursorMode == .absolute, let k = d.array(forKey: "NOAHGestureAbsMap") as? [Double] {
            c.absoluteMap = AbsolutePointerMap(coefficients: k)
        }
        if let v = d.object(forKey: "NOAHGestureBaseGain") as? Double, v >= 0.3, v <= 2 { c.baseGain = CGFloat(v) }
        if let v = d.object(forKey: "NOAHGestureMaxAccel") as? Double, v >= 1, v <= 8 { c.maxAccelerationGain = CGFloat(v) }
        if let v = d.object(forKey: "NOAHGestureAccelExponent") as? Double, v >= 0.5, v <= 4 { c.accelerationExponent = CGFloat(v) }
        if let v = d.object(forKey: "NOAHGestureAccelSpeed") as? Double, v >= 3, v <= 40 { c.accelerationSpeedRef = CGFloat(v) }
        if let v = d.object(forKey: "NOAHGestureAccelSoftness") as? Double, v >= 0, v <= 1 { c.accelerationSoftness = CGFloat(v) }
        if let on = d.object(forKey: "NOAHGestureClutch") as? Bool { c.clutchEnabled = on }
        if let on = d.object(forKey: "NOAHGestureEngine") as? Bool { c.engineCursor = on }
        if let on = d.object(forKey: "NOAHGestureTextPinch") as? Bool { c.textPinchSelect = on }
        if let on = d.object(forKey: "NOAHGestureTargetBrake") as? Bool { c.targetBrake = on }
        if let on = d.object(forKey: "NOAHGesturePauseLive") as? Bool { c.pauseDuringLiveAndCamera = on }
        switch d.string(forKey: "NOAHGestureMainHand") {
        case "esquerda": c.mainHand = -1
        case "nenhuma": c.mainHand = 0
        default: c.mainHand = 1
        }
        if let v = d.object(forKey: "NOAHGestureRestDeadzone") as? Double, v >= 0, v <= 0.08 { c.restDeadzone = CGFloat(v) }
        if let v = d.object(forKey: "NOAHGestureFourDistance") as? Double, v >= 0.4, v <= 1.4 { c.fourFingerMinDistance = CGFloat(v) }
        if let v = d.object(forKey: "NOAHGestureFourVelocity") as? Double, v >= 0, v <= 8 { c.fourFingerMinVelocity = max(CGFloat(v), 2) }
        if let v = d.object(forKey: "NOAHGestureFourCooldown") as? Double, v >= 0.3, v <= 1.2 { c.fourFingerCooldown = v }
        if let v = d.object(forKey: "NOAHGestureFourPinchBlock") as? Double, v >= 0.2, v <= 1.5 { c.fourFingerPinchBlock = v }
        return c
    }
}

extension VirtualMouseConfig {
    /// Grava os números calibrados (treino com câmera › "Salvar calibração"). Os demais ficam como estão.
    func save(to d: UserDefaults = .standard) {
        d.set(Double(cursorGain), forKey: "NOAHGestureGain")
        d.set(filterMinCutoff, forKey: "NOAHGestureMinCutoff")
        d.set(filterBeta, forKey: "NOAHGestureBeta")
        d.set(Double(deadbandRadius), forKey: "NOAHGestureDeadzone")
        d.set(Double(dragSlop), forKey: "NOAHGestureDragSlop")
        d.set(Double(pinchOn), forKey: "NOAHGesturePinchOn")
        d.set(Double(pinchOff), forKey: "NOAHGesturePinchOff")
        d.set(Double(dwellRadius), forKey: "NOAHGestureDwellRadius")
        d.set(Double(fourFingerMinDistance), forKey: "NOAHGestureFourDistance")
        d.set(Double(fourFingerMinVelocity), forKey: "NOAHGestureFourVelocity")
        d.set(fourFingerCooldown, forKey: "NOAHGestureFourCooldown")
        d.set(fourFingerPinchBlock, forKey: "NOAHGestureFourPinchBlock")
    }
}

/// Freio do cursor quando polegar e indicador se aproximam (intenção de clique).
enum IntentBrake {
    /// 1 = velocidade normal; cai até `brakeMinScale` quando a distância chega no limiar da pinça.
    static func scale(pinchDistance d: CGFloat?, pinchOn: CGFloat = HandGestureClassifier.pinchOn,
                      config c: VirtualMouseConfig = VirtualMouseConfig()) -> CGFloat {
        guard let d, c.brakeStart > pinchOn else { return 1 }
        if d >= c.brakeStart { return 1 }
        // Mergulho pré-pinça (razão < 0,34): a base do indicador desce junto com o polegar; 85% do deslocamento é
        // esse mergulho, não mira. Amortece 85% (validado em 50 mil sessões no núcleo headless).
        if d < 0.34 { return 0.15 }
        let k = min(max((d - pinchOn) / (c.brakeStart - pinchOn), 0), 1)
        return c.brakeMinScale + (1 - c.brakeMinScale) * k
    }
}

/// Contagem nativa de cliques (`mouseEventClickState`): cliques no mesmo lugar dentro do intervalo de clique duplo
/// do macOS viram 2 e 3 (clique duplo/triplo de verdade nos apps).
struct ClickCounter: Sendable {
    var interval: TimeInterval
    var radius: CGFloat = 6
    private var lastAt: TimeInterval?
    private var lastPoint: CGPoint?
    private var count: Int64 = 0

    init(interval: TimeInterval) { self.interval = interval }

    mutating func next(at p: CGPoint, time t: TimeInterval) -> Int64 {
        if let a = lastAt, let q = lastPoint, t - a <= interval, hypot(p.x - q.x, p.y - q.y) <= radius {
            count = min(count + 1, 3)
        } else {
            count = 1
        }
        lastAt = t; lastPoint = p
        return count
    }
}

/// Clique por permanência: o cursor parado (dentro de `radius`) por `hold` segundos = clique simples ali.
/// Só arma depois de o cursor ANDAR `rearm` pt (ao assumir o cursor e depois de cada clique): mão descansando
/// apontada não fica clicando sem parar no mesmo lugar.
struct DwellClickDetector: Sendable {
    var hold: TimeInterval = 1.5
    var radius: CGFloat = 14
    var rearm: CGFloat = 40
    var cooldown: TimeInterval = 0

    private var origin: CGPoint?
    private var lastFireAt: TimeInterval?
    private var armed = false
    private var anchor: CGPoint?
    private var since: TimeInterval?

    init() {}

    init(config c: VirtualMouseConfig) { hold = c.dwellTime; radius = c.dwellRadius; rearm = c.dwellRearm; cooldown = c.dwellCooldown }

    /// Tudo do zero: precisa andar `rearm` antes do próximo clique.
    mutating func reset() { origin = nil; armed = false; anchor = nil; since = nil }

    /// Pose que não é de apontar (pinça, rolagem…): recomeça a contagem, mas continua armado.
    mutating func pause() { anchor = nil; since = nil }

    /// Fração (0…1) do tempo já parado, para o anel em volta do cursor; nil = não está contando.
    func progress(at t: TimeInterval) -> Double? {
        guard armed, let s = since else { return nil }
        return min(max((t - s) / hold, 0), 1)
    }

    /// Devolve o ponto do clique quando completa o tempo parado. `canFire` false (nada clicável debaixo do cursor):
    /// o armar continua valendo, mas a contagem não corre.
    mutating func update(cursor p: CGPoint, at t: TimeInterval, canFire: Bool = true) -> CGPoint? {
        guard armed else {
            guard let o = origin else { origin = p; return nil }
            if hypot(p.x - o.x, p.y - o.y) >= rearm { armed = true; anchor = canFire ? p : nil; since = canFire ? t : nil }
            return nil
        }
        let cooling = lastFireAt.map { t - $0 < cooldown } ?? false
        guard canFire, !cooling else { anchor = nil; since = nil; return nil }
        guard let a = anchor, let s = since else { anchor = p; since = t; return nil }
        if hypot(p.x - a.x, p.y - a.y) > radius { anchor = p; since = t; return nil }
        guard t - s >= hold else { return nil }
        armed = false; origin = a; anchor = nil; since = nil; lastFireAt = t
        return a
    }
}

/// Tolerância a falhas curtas do Vision: até `tolerance` quadros seguidos sem mão são ignorados (o último estado
/// fica: pinça, arrasto, rolagem). Um quadro só sem mão soltava o arrasto no meio.
struct MissedFrameBridge: Sendable {
    var tolerance: Int = 2
    private(set) var missed = 0

    init(tolerance: Int = 2) { self.tolerance = tolerance }

    /// true = ignore este quadro vazio (ainda dentro da tolerância).
    mutating func shouldHold(handSeen: Bool) -> Bool {
        if handSeen { missed = 0; return false }
        missed += 1
        return missed <= tolerance
    }

    mutating func reset() { missed = 0 }
}

/// Rolagem em LINHA com 2 dedos (joystick vertical a partir de onde os dedos entraram). Até 02/12/2026 a conta ficava
/// solta no `GestureDriveTracker`: velocidade = (desvio − 0,15) × 1800 pt/s, arredondada a cada quadro (abaixo de
/// ~0,5 pt por quadro não rolava nada), régua = palma DO QUADRO (palma tremendo = rolagem aos trancos) e um quadro com
/// a pose piscando zerava a âncora (a rolagem parava e recomeçava do zero). Valores escolhidos pela simulação de
/// pessoas diferentes (`Tests/GestureTuneAll.swift`, SIM_MODE=tune).
struct LineScrollController: Sendable {
    /// Zona morta (palmas) em volta da âncora.
    var dead: CGFloat = 0.15
    /// pt/s por palma além da zona morta (com `exponent` 1).
    var gain: CGFloat = 1800
    /// Curva: 1 = linear; > 1 = devagar perto da âncora (leitura fina) e rápido longe.
    var exponent: CGFloat = 1
    var maxSpeed: CGFloat = 9000
    /// Constante de tempo (s) que suaviza a velocidade (0 = sem suavizar).
    var smoothing: TimeInterval = 0
    /// Por quanto tempo a pose pode "piscar" para outra sem perder a âncora (s).
    var grace: TimeInterval = 0

    private(set) var anchor: CGFloat?
    private var lastSeen: TimeInterval = -10
    private var velocity: CGFloat = 0
    private var carry: CGFloat = 0

    init() {}

    mutating func reset() { anchor = nil; velocity = 0; carry = 0 }

    /// Quadro SEM a pose de rolagem: só esquece a âncora depois da tolerância.
    mutating func poseLost(at t: TimeInterval) {
        if t - lastSeen > grace { reset() }
    }

    /// Recomeça a linha deste ponto (saída do círculo, voltar/avançar), sem tranco.
    mutating func reanchor(_ y: CGFloat) { anchor = y; velocity = 0; carry = 0 }

    /// `y` = altura da ponta (Vision, y para CIMA); `ruler` = régua da palma. Devolve pixels para
    /// `GestureEventPoster.scroll` (mão sobe = negativo, como era).
    mutating func update(y: CGFloat, ruler: CGFloat, dt: TimeInterval, at t: TimeInterval) -> Int32 {
        lastSeen = t
        guard ruler > 0.001 else { return 0 }
        guard let a = anchor else { anchor = y; return 0 }
        let off = (y - a) / ruler
        let mag = max(0, abs(off) - dead)
        let target: CGFloat = mag > 0 ? min(gain * pow(mag, exponent), maxSpeed) * (off > 0 ? -1 : 1) : 0
        if smoothing > 0 { velocity += (target - velocity) * CGFloat(dt / (smoothing + dt)) } else { velocity = target }
        carry += velocity * CGFloat(dt)
        let px = carry.rounded(.towardZero)
        carry -= px
        return Int32(px)
    }
}

/// Rolagem pela DIREÇÃO dos 2 dedos (02/12/2026, 12ª parte, ideia dela): "2 dedos apontando para cima, rola para
/// cima; apontados para baixo, rola para baixo, sem precisar ficar rolando; parei, para de rolar". A entrada é a
/// inclinação vertical do vetor base → ponta (média do indicador e do médio), em palmas, com y para CIMA, menos o
/// "meio" dela. O meio é aprendido sozinho do dedo apontado para a tela no uso normal do cursor (`learnNeutral`).
/// Mais inclinado = mais rápido; voltar para o meio ou baixar os dedos = para NA HORA (sem suavizar a parada).
struct TiltScrollController: Sendable {
    /// Zona do meio (palmas): dentro dela não rola. Para sair de uma rolagem basta voltar a `dead * release`.
    var dead: CGFloat = 0.25
    var release: CGFloat = 0.75
    /// pt/s por palma além da zona (com `exponent`).
    var gain: CGFloat = 2500
    var exponent: CGFloat = 1.5
    var maxSpeed: CGFloat = 5000
    /// Constante de tempo (s) só na ACELERAÇÃO (a parada é imediata).
    var smoothing: TimeInterval = 0.08
    /// Inclinação firme por este tempo antes de começar (o dedo do meio subindo não rola).
    var engage: TimeInterval = 0.12
    /// Quanto a pose pode "piscar" sem parar (s).
    var grace: TimeInterval = 0.1
    /// Aprendizado do meio (fração por quadro apontado) e limite (palmas).
    var neutralRate: CGFloat = 0.01
    var neutralLimit: CGFloat = 0.6
    /// Inclinação (palmas) dos 2 dedos apontados de vez para cima ou para baixo. Cada sentido é medido na PRÓPRIA faixa
    /// (do meio até o extremo): com o meio aprendido acima de zero (dedo apontado para a tela fica um pouco para cima),
    /// para cima sobrava pouca faixa (lento) e para baixo muita (rápido demais) — pedido dela, 02/12/2026: "meio termo".
    var fullTilt: CGFloat = 0.8

    private(set) var neutral: CGFloat = 0
    private(set) var rolling = false
    private var direction: CGFloat = 0
    private var tiltSince: TimeInterval?
    private var lastSeen: TimeInterval = -10
    private var velocity: CGFloat = 0
    private var carry: CGFloat = 0

    init() {}

    mutating func reset() { rolling = false; direction = 0; tiltSince = nil; velocity = 0; carry = 0 }

    /// Quadro com UM dedo apontado (cursor): ensina onde fica "apontar para a tela".
    mutating func learnNeutral(tilt: CGFloat) {
        guard tilt.isFinite, abs(tilt) < 1.5 else { return }
        neutral += (tilt - neutral) * neutralRate
        neutral = min(max(neutral, -neutralLimit), neutralLimit)
    }

    /// Quadro sem a pose de 2 dedos: para depois da tolerância.
    mutating func poseLost(at t: TimeInterval) {
        if t - lastSeen > grace { reset() }
    }

    /// Devolve pixels para `GestureEventPoster.scroll` (positivo = sobe a página, negativo = desce).
    mutating func update(tilt: CGFloat, dt: TimeInterval, at t: TimeInterval) -> Int32 {
        lastSeen = t
        guard tilt.isFinite else { return 0 }
        let off = tilt - neutral
        let limit = rolling ? dead * release : dead
        let sign: CGFloat = off > 0 ? 1 : -1
        if abs(off) <= limit || (rolling && sign != direction) {
            reset()
            return 0
        }
        if !rolling {
            if tiltSince == nil || sign != direction { tiltSince = t; direction = sign }
            guard t - (tiltSince ?? t) >= engage else { return 0 }
            rolling = true
        }
        let deadOut = dead * release
        let reach = max(fullTilt - direction * neutral, deadOut + 0.15)
        let mag = (abs(off) - deadOut) / (reach - deadOut) * max(fullTilt - deadOut, 0.15)
        let target = min(gain * pow(max(mag, 0), exponent), maxSpeed) * direction
        if smoothing > 0 { velocity += (target - velocity) * CGFloat(dt / (smoothing + dt)) } else { velocity = target }
        carry += velocity * CGFloat(dt)
        let px = carry.rounded(.towardZero)
        carry -= px
        return Int32(px)
    }
}

/// Rolagem em CÍRCULO (02/12/2026, pedido dela): "quando estou rolando para baixo vou fazendo uma volta com o dedo,
/// e para cima a mesma volta no sentido oposto; o gesto tem que ser natural e fluido". Mede quanto a ponta do dedo
/// girou em volta do centro do próprio movimento (últimos `window` s). Entra no modo círculo com ≥ `engageAngle`
/// radianos no mesmo sentido e raio ≥ `minRadius` palmas; a partir daí devolve o giro de cada quadro (rolagem
/// contínua, proporcional à velocidade da volta). Ponto em palmas, espelhado, y para cima: + = anti-horário para ela.
struct CircularScrollDetector: Sendable {
    var minRadius: CGFloat = 0.08
    var engageAngle: CGFloat = .pi * 0.45
    var window: TimeInterval = 0.6

    private var points: [(t: TimeInterval, p: CGPoint)] = []
    private var turns: [(t: TimeInterval, d: CGFloat)] = []
    private var lastAngle: CGFloat?
    private(set) var engaged = false
    /// Começo de volta DE VERDADE: giro no mesmo sentido, movimento redondo e do tamanho mínimo. (Até 02/12/2026 bastava
    /// o giro somado; o tremor da leitura com a mão parada somava giro e o "começo de volta" ficava ligado quase o tempo
    /// todo — a rolagem em linha parava e o voltar/avançar não disparava. Simulação: Tests/GestureTuneAll.swift.)
    private var startingTurn = false

    init() {}

    mutating func reset() { points.removeAll(); turns.removeAll(); lastAngle = nil; engaged = false; startingTurn = false }

    /// Giro acumulado na janela (radianos, com sinal).
    var recentTurn: CGFloat { turns.map(\.d).reduce(0, +) }

    /// Começo de volta (ainda não engatou, mas já girou um pouco): a rolagem em linha não deve agir.
    var isCandidate: Bool { engaged || startingTurn }

    /// Giro deste quadro quando está no modo círculo; nil = não é círculo.
    mutating func update(point p: CGPoint, at t: TimeInterval) -> CGFloat? {
        points.append((t, p))
        points.removeAll { t - $0.t > window }
        turns.removeAll { t - $0.t > window }
        guard points.count >= 4 else { lastAngle = nil; return nil }
        let n = CGFloat(points.count)
        let c = CGPoint(x: points.map(\.p.x).reduce(0, +) / n, y: points.map(\.p.y).reduce(0, +) / n)
        // Tamanho do movimento (maior distância ao centro) e "redondeza": em linha reta o giro não conta.
        let radius = points.map { hypot($0.p.x - c.x, $0.p.y - c.y) }.max() ?? 0
        var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0
        for q in points { let dx = q.p.x - c.x, dy = q.p.y - c.y; sxx += dx * dx; syy += dy * dy; sxy += dx * dy }
        let tr = sxx + syy, det = sxx * syy - sxy * sxy
        let disc = max(0, tr * tr / 4 - det).squareRoot()
        let major = tr / 2 + disc, minor = max(0, tr / 2 - disc)
        let round = major > 0 ? (minor / major).squareRoot() : 0
        let angle = atan2(p.y - c.y, p.x - c.x)
        defer { lastAngle = angle }
        guard radius >= minRadius, let last = lastAngle else {
            if radius < minRadius * 0.6 { engaged = false; turns.removeAll() }
            startingTurn = false
            return nil
        }
        var d = angle - last
        if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
        guard abs(d) < 2.0 else { return engaged ? 0 : nil }   // salto do outro lado do centro: não é giro
        turns.append((t, d))
        let sum = recentTurn
        if !engaged {
            // Mesmo sentido: a soma tem que ser quase toda do mesmo lado (vai-e-vem em linha não engata).
            let same = turns.map(\.d).filter { ($0 > 0) == (sum > 0) }.reduce(0) { $0 + abs($1) }
            let total = turns.map { abs($0.d) }.reduce(0, +)
            let consistent = round >= 0.25 && total > 0 && same / total >= 0.8
            startingTurn = consistent && abs(sum) >= engageAngle * 0.4
            if abs(sum) >= engageAngle, consistent { engaged = true }
        } else if abs(sum) < engageAngle * 0.3 {
            engaged = false
        }
        return engaged ? d : nil
    }
}

/// 2 dedos arrastados para o lado = VOLTAR / AVANÇAR (02/12/2026, pedido dela: "o gesto de voltar do macOS, no Chrome
/// ou no Safari"). Movimento rápido de lado (≥ `threshold` palmas em ≤ `window` s, bem mais de lado que de pé); a mão
/// voltando ao meio logo depois (sentido oposto em até `returnGuard` s) não conta. Como no trackpad: dedos para a
/// DIREITA dela = voltar; para a ESQUERDA = avançar. Ponto em palmas, espelhado (x cresce para a direita dela).
struct TwoFingerSwipeDetector: Sendable {
    var threshold: CGFloat = 0.7
    var dominance: CGFloat = 1.8
    var window: TimeInterval = 0.5
    var cooldown: TimeInterval = 0.6
    var returnGuard: TimeInterval = 1.5

    private var history: [(t: TimeInterval, p: CGPoint)] = []
    private var blockedUntil: TimeInterval = 0
    private var lastFired: (dir: Int, at: TimeInterval)?

    init() {}

    mutating func reset() { history.removeAll() }

    /// +1 = direita (voltar), −1 = esquerda (avançar), nil = nada.
    mutating func update(point p: CGPoint, at t: TimeInterval) -> Int? {
        history.append((t, p))
        history.removeAll { t - $0.t > window }
        guard t >= blockedUntil, let first = history.first else { return nil }
        let dx = p.x - first.p.x, dy = p.y - first.p.y
        guard abs(dx) >= threshold, abs(dx) >= abs(dy) * dominance else { return nil }
        let dir = dx > 0 ? 1 : -1
        history.removeAll()
        blockedUntil = t + cooldown
        if let l = lastFired, l.dir == -dir, t - l.at <= returnGuard {
            lastFired = nil   // a volta da mão: consome sem agir
            return nil
        }
        lastFired = (dir, t)
        return dir
    }
}

// MARK: - Copiar e colar pela pinça (02/12/2026, pedido dela)

/// Polegar + ANELAR = copiar (⌘C); polegar + MINDINHO = colar (⌘V). Fora da zona dos botões da janela.
/// Só vale com o dedo esticado há pouco (`fingerRecentlyUp`): apontando, o polegar descansa nos dedos DOBRADOS
/// (mesma lição do B81) — o jeito certo é abrir a mão e encostar o polegar. Dispara uma vez ao confirmar
/// (`confirmFrames` quadros), com o indicador LONGE do polegar (não é a pinça normal) e só um dos dois dedos;
/// rearma quando o dedo se afasta (`off`), com `cooldown` entre um e outro.
enum ClipboardAction: String, Sendable { case copy, paste }

struct ClipboardPinchDetector: Sendable {
    var on: CGFloat = 0.26
    var off: CGFloat = 0.38
    /// 4 quadros (02/12/2026: "copiar" falso no teste real; na simulação 4 pega 92% e não dispara sozinho).
    var confirmFrames = 4
    var cooldown: TimeInterval = 1.0
    private var streak: [ClipboardAction: Int] = [:]
    private var armed: Set<ClipboardAction> = [.copy, .paste]
    private var blockedUntil: TimeInterval = 0

    init() {}

    mutating func reset() { streak = [:] }

    /// Distâncias polegar → ponta (palmas); nil = sem leitura ou dedo não esticado há pouco.
    mutating func update(index: CGFloat?, ring: CGFloat?, little: CGFloat?, at t: TimeInterval) -> ClipboardAction? {
        let ds: [ClipboardAction: CGFloat?] = [.copy: ring, .paste: little]
        for (a, d) in ds where (d ?? 1) > off { armed.insert(a) }
        guard (index ?? 1) > off else { streak = [:]; return nil }
        for (a, d) in ds {
            if let d, d < on, armed.contains(a) { streak[a, default: 0] += 1 } else { streak[a] = 0 }
        }
        let ready = ds.keys.filter { (streak[$0] ?? 0) >= confirmFrames }
        guard ready.count == 1, let a = ready.first, t >= blockedUntil else { return nil }
        streak = [:]
        armed.remove(a)
        blockedUntil = t + cooldown
        return a
    }
}

// MARK: - Uma mão por vez (02/12/2026, pedido dela)

/// "Ele tem que identificar uma mão por vez": a mão que está no controle fica TRAVADA (direita ou esquerda, pela
/// `chirality` do Vision) e a outra é ignorada — mexer no cabelo com a outra mão não faz nada. A outra só assume
/// depois que a travada some da imagem por `releaseAfter`. Sem trava, mão parada no alto da imagem (altura da
/// cabeça: palma com y do Vision acima de `headZoneY`) não assume.
/// `chirality`: 1 = direita, -1 = esquerda, 0 = desconhecida (não trava; vale como antes).
struct HandLock: Sendable {
    /// Candidato do quadro: lado pela `chirality` do Vision (1 direita, -1 esquerda, 0 desconhecida), y da palma e o
    /// centro da palma (Vision 0…1).
    struct Candidate: Sendable {
        var chirality: Int
        var palmY: CGFloat?
        var palm: CGPoint?
        init(chirality: Int, palmY: CGFloat?, palm: CGPoint? = nil) { self.chirality = chirality; self.palmY = palmY; self.palm = palm }
    }

    /// Uma mão acompanhada quadro a quadro pela POSIÇÃO (o rótulo do Vision pisca: ~1 em 25 quadros vem trocado ou
    /// "desconhecido"); o lado dela é uma VOTAÇÃO dos rótulos, não o rótulo de um quadro só.
    private struct Track: Sendable {
        var id: Int
        var pos: CGPoint
        var vel = CGVector.zero
        var score: CGFloat
        var lastSeen: TimeInterval
        var firstSeen: TimeInterval = 0
        var y: CGFloat
        var primarySince: TimeInterval?
        var side: Int { score > 0.3 ? 1 : (score < -0.3 ? -1 : 0) }
    }

    /// A mão no controle sumiu por este tempo = a outra pode assumir (antes 1,5 s; simulação de 2 mãos, 02/12/2026).
    var releaseAfter: TimeInterval = 1.0
    var headZoneY: CGFloat = 0.75
    /// MÃO PRINCIPAL (02/12/2026, pedido dela: "sou destra, a principal é a direita; quando ela não estiver em vista,
    /// pode usar a esquerda"): 1 = direita, -1 = esquerda, 0 = nenhuma (a primeira que aparecer controla, como antes).
    var primary: Int = 1
    /// A principal de volta, abaixo da cabeça e firme por este tempo, retoma o controle da outra (nunca no meio de uma
    /// pinça/arrasto: `busy`).
    var reclaimAfter: TimeInterval = 0.4
    /// Associação quadro → mão: até esta distância da posição prevista; com rótulo CONTRÁRIO só bem perto e logo depois.
    var gate: CGFloat = 0.18
    var contradictGate: CGFloat = 0.04

    private var tracks: [Track] = []
    private var control: Int?
    private var nextID = 1
    private(set) var switches = 0

    init() {}

    /// Lado da mão no controle (1 direita, -1 esquerda, 0 desconhecido); nil = ninguém no controle.
    var locked: Int? {
        guard let c = control, let t = tracks.first(where: { $0.id == c }) else { return nil }
        return t.side
    }
    /// Identidade da mão no controle (muda a cada troca de mão, mesmo com lado desconhecido).
    var controlID: Int? { control }

    mutating func reset() { tracks.removeAll(); control = nil }

    /// Jeito antigo (só lado e altura).
    mutating func choose(_ hands: [(chirality: Int, palmY: CGFloat?)], at t: TimeInterval, busy: Bool = false) -> Int? {
        choose(hands.map { Candidate(chirality: $0.chirality, palmY: $0.palmY,
                                     palm: $0.palmY.map { CGPoint(x: 0.5, y: $0) }) }, at: t, busy: busy)
    }

    /// Devolve o índice da mão que controla neste quadro, ou nil (ignorar o quadro).
    mutating func choose(_ hands: [Candidate], at t: TimeInterval, busy: Bool = false) -> Int? {
        // Mãos que sumiram há mais que `releaseAfter` (ou 0,3 s, se não controlam) saem da lista.
        tracks.removeAll { t - $0.lastSeen > ($0.id == control ? releaseAfter : 0.3) }
        if let c = control, !tracks.contains(where: { $0.id == c }) { control = nil }

        // Associa cada candidato a uma mão acompanhada (mais perto da posição prevista primeiro).
        var assigned: [Int: Int] = [:]   // id da mão → índice do candidato
        var pairs: [(d: CGFloat, ti: Int, ci: Int)] = []
        for (ti, tr) in tracks.enumerated() {
            let dt = CGFloat(min(t - tr.lastSeen, 0.2))
            let pred = CGPoint(x: tr.pos.x + tr.vel.dx * dt, y: tr.pos.y + tr.vel.dy * dt)
            for (ci, h) in hands.enumerated() {
                guard let p = h.palm else { continue }
                let d = hypot(p.x - pred.x, p.y - pred.y)
                // Rótulo contrário: mão vista há pouco = vale a POSIÇÃO (o rótulo pisca) com uma pequena penalidade;
                // mão sumida há mais tempo = é a OUTRA mão que apareceu ali (a direita saiu, a esquerda entrou no lugar).
                let contradicts = h.chirality != 0 && tr.side != 0 && h.chirality != tr.side
                let recent = t - tr.lastSeen <= 0.15
                if contradicts && !recent { continue }
                if d <= (contradicts ? contradictGate * 1.5 : gate) { pairs.append((d + (contradicts ? contradictGate : 0), ti, ci)) }
            }
        }
        pairs.sort { $0.d < $1.d }
        var usedT = Set<Int>(), usedC = Set<Int>()
        for p in pairs where !usedT.contains(p.ti) && !usedC.contains(p.ci) {
            usedT.insert(p.ti); usedC.insert(p.ci)
            var tr = tracks[p.ti]
            let h = hands[p.ci], pos = h.palm!
            let dt = CGFloat(max(t - tr.lastSeen, 1e-3))
            let k: CGFloat = 0.5
            tr.vel = CGVector(dx: tr.vel.dx + ((pos.x - tr.pos.x) / dt - tr.vel.dx) * k, dy: tr.vel.dy + ((pos.y - tr.pos.y) / dt - tr.vel.dy) * k)
            tr.pos = pos; tr.lastSeen = t; tr.y = h.palmY ?? pos.y
            if h.chirality != 0 { tr.score += (CGFloat(h.chirality) - tr.score) * 0.35 }
            tracks[p.ti] = tr
            assigned[tr.id] = p.ci
        }
        // Candidato sem mão acompanhada = mão nova (no máximo 2; substitui a que sumiu há mais tempo e não controla).
        for (ci, h) in hands.enumerated() where !usedC.contains(ci) {
            guard let pos = h.palm ?? h.palmY.map({ CGPoint(x: 0.5, y: $0) }) else { continue }
            if tracks.count >= 2 {
                guard let old = tracks.indices.filter({ tracks[$0].id != control && assigned[tracks[$0].id] == nil })
                        .min(by: { tracks[$0].lastSeen < tracks[$1].lastSeen }) else { continue }
                tracks.remove(at: old)
            }
            let tr = Track(id: nextID, pos: pos, score: CGFloat(h.chirality), lastSeen: t, firstSeen: t, y: h.palmY ?? pos.y)
            nextID += 1
            tracks.append(tr)
            assigned[tr.id] = ci
        }
        func usable(_ tr: Track) -> Bool { tr.y < headZoneY }

        // A principal voltou enquanto a outra controla: firme por `reclaimAfter` (e fora de pinça) = retoma.
        if let c = control, primary != 0, let ct = tracks.first(where: { $0.id == c }), ct.side != primary {
            for i in tracks.indices where tracks[i].id != c {
                let ok = tracks[i].side == primary && usable(tracks[i]) && assigned[tracks[i].id] != nil
                if ok {
                    if tracks[i].primarySince == nil { tracks[i].primarySince = t }
                    if !busy, t - (tracks[i].primarySince ?? t) >= reclaimAfter - 1e-9 {
                        control = tracks[i].id; switches += 1
                        tracks[i].primarySince = nil
                        return assigned[tracks[i].id]
                    }
                } else if t - tracks[i].lastSeen > 0.15 || (tracks[i].side != primary && tracks[i].side != 0) || !usable(tracks[i]) {
                    tracks[i].primarySince = nil
                }
            }
        }
        if let c = control { return assigned[c] }
        // Ninguém no controle: a principal primeiro; senão a primeira abaixo da cabeça. Decide olhando as mãos vistas
        // AGORA HÁ POUCO (0,3 s), não só neste quadro: a direita sumida por um quadro não entrega o cursor à esquerda.
        let recent = tracks.filter { usable($0) && t - $0.lastSeen <= 0.3 }
        guard !recent.isEmpty else { return nil }
        // Duas mãos aparecendo juntas: espera a votação do lado (0,1 s) — um rótulo trocado no 1º quadro entregava o
        // cursor à esquerda por meio segundo (simulação de 2 mãos).
        if recent.count > 1, recent.contains(where: { t - $0.firstSeen < 0.1 - 1e-9 }) { return nil }
        // A mais "principal" pela votação (dois rótulos trocados seguidos deixam a direita indecisa, não esquerda).
        let pick: Track
        if primary != 0, let p = recent.max(by: { $0.score * CGFloat(primary) < $1.score * CGFloat(primary) }),
           p.side != -primary {
            guard assigned[p.id] != nil else { return nil }   // a principal está aqui, só falhou este quadro: espera
            pick = p
        } else {
            guard let f = recent.first(where: { assigned[$0.id] != nil }) else { return nil }
            pick = f
        }
        control = pick.id; switches += 1
        return assigned[pick.id]
    }
}

// MARK: - Mira absoluta (02/12/2026, pedido dela)

/// O que a mira lê da mão: a BASE do indicador na imagem (Vision 0…1) e a DIREÇÃO do dedo (base → ponta, em palmas).
/// Log de 02/12/2026: ela aponta girando o dedo e o pulso — a palma ficou em x 0,34–0,44 / y 0,32–0,41 nos 9 alvos e
/// o mapa só pela base errou 377 pt. A direção do dedo é o que muda de um alvo para o outro.
struct AimFeature: Sendable, Equatable {
    var base: CGPoint
    var dir: CGVector

    init(base: CGPoint, dir: CGVector = .zero) { self.base = base; self.dir = dir }

    var values: [Double] { [Double(base.x), Double(base.y), Double(dir.dx), Double(dir.dy)] }
}

/// "Eu aponto para o canto e a IA tem que entender que aquele canto é aquela peça": mapa linear aprendido na
/// calibração (9 alvos: meio, 4 lados, 4 cantos) de base + direção do indicador para o ponto da tela (CG):
/// x' = a·bx + b·by + c·dx + d·dy + e (idem y'). O espelho e a inclinação da câmera saem da própria conta.
/// Mapas antigos de 6 números (só a base) continuam valendo (direção com peso 0).
struct AbsolutePointerMap: Sendable, Equatable {
    var coefficients: [Double]

    init?(coefficients: [Double]) {
        guard coefficients.allSatisfy({ $0.isFinite }) else { return nil }
        if coefficients.count == 10 {
            self.coefficients = coefficients
        } else if coefficients.count == 6 {
            let k = coefficients
            self.coefficients = [k[0], k[1], 0, 0, k[2], k[3], k[4], 0, 0, k[5]]
        } else {
            return nil
        }
    }

    func apply(_ f: AimFeature) -> CGPoint {
        let k = coefficients, v = f.values
        let x = k[0] * v[0] + k[1] * v[1] + k[2] * v[2] + k[3] * v[3] + k[4]
        let y = k[5] * v[0] + k[6] * v[1] + k[7] * v[2] + k[8] * v[3] + k[9]
        return CGPoint(x: x, y: y)
    }

    func apply(_ p: CGPoint) -> CGPoint { apply(AimFeature(base: p)) }

    static func fit(raw: [CGPoint], screen: [CGPoint]) -> (map: AbsolutePointerMap, rms: CGFloat)? {
        fit(features: raw.map { AimFeature(base: $0) }, screen: screen)
    }

    /// Mínimos quadrados com as medidas centradas e um freio pequeno (ridge, 0,1% da variância): com 9 alvos e a base
    /// quase parada, o freio evita pesos absurdos numa medida que não variou. nil = alvos de menos ou mão/dedo iguais
    /// em todos. `rms` = erro médio (pt) nos próprios alvos.
    static func fit(features: [AimFeature], screen: [CGPoint]) -> (map: AbsolutePointerMap, rms: CGFloat)? {
        guard features.count == screen.count, features.count >= 5 else { return nil }
        let n = Double(features.count)
        let xs = features.map(\.values)
        let mean = (0..<4).map { j in xs.map { $0[j] }.reduce(0, +) / n }
        let mu = screen.map { Double($0.x) }.reduce(0, +) / n, mv = screen.map { Double($0.y) }.reduce(0, +) / n
        var c = Array(repeating: Array(repeating: 0.0, count: 4), count: 4)
        var bu = [0.0, 0.0, 0.0, 0.0], bv = [0.0, 0.0, 0.0, 0.0]
        for (x, s) in zip(xs, screen) {
            let z = (0..<4).map { x[$0] - mean[$0] }
            for i in 0..<4 {
                for j in 0..<4 { c[i][j] += z[i] * z[j] }
                bu[i] += z[i] * (Double(s.x) - mu); bv[i] += z[i] * (Double(s.y) - mv)
            }
        }
        let trace = (0..<4).map { c[$0][$0] }.reduce(0, +)
        guard trace > 1e-6 else { return nil }
        let lambda = trace * 1e-3
        for i in 0..<4 { c[i][i] += lambda }
        guard let wu = solve(c, bu), let wv = solve(c, bv) else { return nil }
        let eu = mu - (0..<4).map { wu[$0] * mean[$0] }.reduce(0, +)
        let ev = mv - (0..<4).map { wv[$0] * mean[$0] }.reduce(0, +)
        guard let map = AbsolutePointerMap(coefficients: wu + [eu] + wv + [ev]) else { return nil }
        let err = zip(features, screen).map { f, s in
            let q = map.apply(f)
            return Double(hypot(q.x - s.x, q.y - s.y))
        }
        return (map, CGFloat((err.map { $0 * $0 }.reduce(0, +) / n).squareRoot()))
    }

    /// Ponta do dedo na faixa que ela já percorreu (5%–95%, no mínimo 0,4 palma): 0…1 com x para a DIREITA dela
    /// (a imagem não é espelhada) e y para BAIXO na tela.
    static func infinityUnit(_ tip: CGPoint, in tips: [CGPoint], palm: CGFloat) -> CGPoint? {
        guard tips.count >= 8, palm > 0 else { return nil }
        func range(_ v: [CGFloat]) -> (lo: CGFloat, hi: CGFloat) {
            let s = v.sorted()
            var lo = s[Int(Double(s.count - 1) * 0.05)], hi = s[Int(Double(s.count - 1) * 0.95)]
            let minSpan = palm * 0.4
            if hi - lo < minSpan { let m = (hi + lo) / 2; lo = m - minSpan / 2; hi = m + minSpan / 2 }
            return (lo, hi)
        }
        let rx = range(tips.map(\.x)), ry = range(tips.map(\.y))
        let u = (rx.hi - tip.x) / (rx.hi - rx.lo), v = (ry.hi - tip.y) / (ry.hi - ry.lo)
        return CGPoint(x: min(max(u, 0), 1), y: min(max(v, 0), 1))
    }

    /// Eliminação de Gauss com pivô parcial (4×4).
    private static func solve(_ m: [[Double]], _ b: [Double]) -> [Double]? {
        let n = b.count
        var a = m, y = b
        for col in 0..<n {
            guard let p = (col..<n).max(by: { abs(a[$0][col]) < abs(a[$1][col]) }), abs(a[p][col]) > 1e-12 else { return nil }
            a.swapAt(col, p); y.swapAt(col, p)
            for r in (col + 1)..<n {
                let f = a[r][col] / a[col][col]
                for k in col..<n { a[r][k] -= f * a[col][k] }
                y[r] -= f * y[col]
            }
        }
        var x = Array(repeating: 0.0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = y[r]
            for k in (r + 1)..<n { s -= a[r][k] * x[k] }
            x[r] = s / a[r][r]
        }
        return x
    }
}

/// Freio do cursor perto de alvos pequenos (botão, caixa de seleção, campo, fechar) e dentro de caixa de diálogo.
/// Puro (sem AX): o rastreador alimenta os quadros dos alvos que o AX achou e pede o fator de cada movimento.
struct TargetBrake {
    /// Fator dentro do alvo; na borda da margem volta a 1.
    var inside: CGFloat = 0.45
    /// Distância (pt) fora do alvo em que o freio começa.
    var margin: CGFloat = 28
    /// Fator em qualquer lugar de uma caixa de diálogo/folha.
    var dialog: CGFloat = 0.8
    /// Velocidade do cursor (pt/s) em que o freio começa a sumir e some de todo: atravessar a tela não freia.
    var reliefFrom: CGFloat = 700
    var reliefTo: CGFloat = 1800
    /// Quanto tempo um alvo achado continua valendo (s).
    var keep: TimeInterval = 1.5

    private(set) var targets: [(frame: CGRect, at: TimeInterval)] = []
    private(set) var dialogAt: TimeInterval = -.infinity

    mutating func reset() { targets.removeAll(); dialogAt = -.infinity }

    mutating func found(frame: CGRect?, inDialog: Bool, at t: TimeInterval) {
        if inDialog { dialogAt = t }
        guard let f = frame, f.width > 2, f.height > 2 else { return }
        targets.removeAll { abs($0.frame.minX - f.minX) < 1 && abs($0.frame.minY - f.minY) < 1 && abs($0.frame.width - f.width) < 1 }
        targets.append((f, t))
        if targets.count > 8 { targets.removeFirst(targets.count - 8) }
    }

    /// Fator (0–1] para o movimento deste quadro, com o cursor em `p` andando a `speed` pt/s.
    mutating func factor(at p: CGPoint, speed: CGFloat, t: TimeInterval) -> CGFloat {
        targets.removeAll { t - $0.at > keep }
        var f: CGFloat = 1
        for tg in targets {
            let dx = max(tg.frame.minX - p.x, 0, p.x - tg.frame.maxX)
            let dy = max(tg.frame.minY - p.y, 0, p.y - tg.frame.maxY)
            let d = hypot(dx, dy)
            if d < margin { f = min(f, inside + (1 - inside) * d / margin) }
        }
        if t - dialogAt < 0.6 { f = min(f, dialog) }
        guard f < 1 else { return 1 }
        let x = min(max((speed - reliefFrom) / max(reliefTo - reliefFrom, 1), 0), 1)
        let relief = x * x * (3 - 2 * x)
        return f + (1 - f) * relief
    }
}

// MARK: - Aceleração da rolagem pela mão (02/12/2026, pedido dela)
//
// "O ângulo de 45° dos dedos parado continua rolando no modo leitura. Se eu estou com o dedo abaixado e descendo a mão,
// ele desce mais rápido, até eu parar. A mesma coisa para cima." A rolagem pelo ângulo NÃO muda; a mão andando no
// MESMO sentido multiplica a velocidade; mão parada (ou indo ao contrário) volta ao normal suave.
struct ScrollHandBoost: Sendable {
    /// Velocidade da mão (palmas/s) abaixo disto não acelera (tremor e o próprio giro dos dedos).
    var dead: CGFloat = 0.35
    /// Quanto multiplica por palma/s acima do `dead`.
    var gain: CGFloat = 2.5
    var maxBoost: CGFloat = 6
    /// Suavização da velocidade da mão (s).
    var smoothing: TimeInterval = 0.1

    private var last: (y: CGFloat, t: TimeInterval)?
    private var v: CGFloat = 0
    private(set) var factor: CGFloat = 1

    init() {}

    mutating func reset() { last = nil; v = 0; factor = 1 }

    /// `handY` = altura da mão na imagem (Vision: para cima = maior) em palmas; `px` = rolagem deste quadro (positivo =
    /// sobe a página). Devolve a rolagem acelerada.
    mutating func apply(px: Int32, handY: CGFloat?, at t: TimeInterval) -> Int32 {
        if let y = handY {
            if let l = last, t > l.t {
                let dt = t - l.t
                let raw = (y - l.y) / CGFloat(dt)
                v += (raw - v) * CGFloat(dt / (smoothing + dt))
            }
            last = (y, t)
        }
        let same = (px > 0 && v > 0) || (px < 0 && v < 0)
        let want = same ? min(1 + gain * max(abs(v) - dead, 0), maxBoost) : 1
        factor += (want - factor) * 0.35   // sobe/desce em poucos quadros (sem tranco)
        guard px != 0 else { return 0 }
        return Int32((CGFloat(px) * factor).rounded())
    }
}
