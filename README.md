# Air Gesture

Controle o cursor do Mac com a mão, na frente da webcam. Aponte com o indicador para mover, faça uma pinça
(polegar + indicador) para clicar e arrastar, e use dois dedos para rolar a página.

Tudo roda no seu Mac, com o Vision da Apple: nenhuma imagem é gravada nem enviada para lugar nenhum.

- App de barra de menus (ícone de mão lá em cima), sem ícone no Dock
- macOS 15 (Sequoia) ou mais novo · Apple Silicon e Intel
- Funciona junto com o mouse e o trackpad (se você mexer no mouse, o Air Gesture continua dali)

## Instalar (pelo DMG)

1. Abra o `AirGesture-<versão>.dmg` e arraste **Air Gesture** para **Aplicativos**.
2. Na primeira vez, clique com o **botão direito** em *Air Gesture* (na pasta Aplicativos) › **Abrir** › **Abrir**.
   O app ainda não é assinado com um Developer ID da Apple, por isso o macOS pergunta.
   - Se não aparecer o botão *Abrir*: **Ajustes do Sistema › Privacidade e Segurança**, role até o fim e clique em
     **Abrir Mesmo Assim**.
   - Pelo Terminal (alternativa): `xattr -dr com.apple.quarantine "/Applications/Air Gesture.app"`
3. Autorize as duas permissões que o app pede:
   - **Câmera** — para ver a mão.
   - **Acessibilidade** — para mover o cursor, clicar e rolar:
     **Ajustes do Sistema › Privacidade e Segurança › Acessibilidade** › ligue **Air Gesture**.
     Assim que a chave liga, o Air Gesture liga sozinho.

> Atualizou o app e o cursor parou de obedecer? Em *Acessibilidade*, remova o Air Gesture (−) e adicione de novo
> (+), ou desligue e ligue a chave. Sem Developer ID, cada versão nova tem uma assinatura diferente e o macOS pede
> a autorização outra vez.

## Gestos

Sente a uns 40–80 cm da câmera, com a mão na frente do peito (abaixo do rosto).

| Gesto | O que faz |
|---|---|
| Apontar com o indicador e mover a mão | move o cursor (mão parada = cursor parado; a mão que treme não faz o cursor tremer) |
| Pinça (encostar polegar e indicador) e soltar | clique (o cursor TRAVA assim que os dedos começam a fechar) |
| Pinça de 3 dedos (polegar + indicador + médio) | botão direito (abre os menus) |
| Duas pinças rápidas no mesmo lugar | clique duplo |
| Pinça, mover com os dedos juntos, abrir | arrastar / selecionar (a mão pode sumir da câmera por até 0,5 s no puxão — tirar uma aba do Chrome, por exemplo — sem soltar) |
| Indicador + médio esticados, apontando para cima / para baixo | rola a página para cima / para baixo (voltar ao meio para); mover a mão no mesmo sentido ACELERA |
| Punho fechado | “embreagem”: o cursor fica parado enquanto você reposiciona a mão |
| Mão aberta → punho → empurrão rápido para a direita | minimiza a janela da frente (⌘M) |
| Mão aberta → fecha rápido → tira da câmera | também minimiza (⌘M) — gesto rápido, não precisa segurar |
| Palma aberta parada (~1 s) | Mostrar Mesa (F3) |
| Polegar + indicador nas DUAS mãos, afastar / juntar | zoom + / zoom − (⌘= / ⌘−), contínuo; para ao fechar a mão |

**Mão principal:** a direita, por padrão. A outra mão só assume quando a principal some da imagem por 1 segundo, e
a principal retoma quando volta. Dá para trocar em *menu › Mão principal* (direita, esquerda ou qualquer uma).

**Palma virada:** com as costas da mão para a câmera (palma virada para você), a mão não interfere em nada; com a
palma para o computador, está prestando atenção. Punho, pinça/arrasto em andamento e a rolagem não são barrados.

**Freio perto de alvos:** perto de botões (OK, Cancelar, Salvar), caixas de seleção, campos de texto, abas, itens de
menu, links e dos 3 botões da janela, o cursor anda mais devagar (45% em cima do alvo, volta ao normal a 28 pt dele;
80% dentro de caixas de diálogo). Mão rápida atravessando a tela não é freada. Liga/desliga no menu.

**Ímã nos alvos:** em cima de um ícone do Dock, de um dos 3 botões da janela, de um item de lista, aba, barra de
ícones ou menu, o cursor prende no centro (dedo parado = fica ali). Mexer ao longo da fileira passa para o próximo,
um de cada vez, deslizando; afastar solta. Na barra de rolagem o cursor fica na linha da barra e anda ao longo dela,
para clicar ou arrastar com a pinça.

**Quadrados:** onde os itens não estão numa linha (vídeos do YouTube/Facebook, ícones do Finder, Fotos, álbuns do
Music) o ímã anda quadrado por quadrado nas quatro direções, até a pinça clicar.

O ímã só pega o que está realmente à vista (uma lista que continua por baixo de uma barra, como no Music, não prende
o cursor) e a mão rápida atravessa os ímãs sem prender.

**Ímã na janela:** cada janela tem 9 ímãs: os 4 cantos e o meio de cada borda (pinçar e arrastar = redimensionar) e o
meio da barra de título (pinçar e arrastar = mover a janela). Afastar a mão solta o ímã.

**Redimensionar pelo canto:** pinçar perto de um canto da janela (até 40 pt para dentro ou 24 pt para fora dele) e
arrastar muda o tamanho da janela direto, pela Acessibilidade, com o canto oposto parado no lugar — não precisa acertar
a borda exata. Pinçar e soltar sem arrastar continua sendo um clique. Para desligar:
`defaults write app.airgesture.AirGesture NOAHGestureWindowCornerResize -bool NO` e desligar/ligar o Air Gesture.

**Câmera do iPhone pelo cabo:** com um iPhone ligado por **cabo USB**, o rastreamento passa para a câmera de
Continuidade dele (perto/sem fio não conta). Se ele ficar 30 s sem ver mão nenhuma (deitado na mesa), volta para a câmera
do Mac até o cabo sair e voltar. Para aceitar só um iPhone:
`defaults write app.airgesture.AirGesture AirGestureIPhoneUDID <UDID>` e
`defaults write app.airgesture.AirGesture AirGestureIPhoneModel <modelo, ex.: iPhone14,5>`.

**Detector de presença:** 30 s sem ninguém na frente (rosto, tronco ou mão) = o rastreio da mão para e a câmera só
confere presença 1×/s; depois de mais 2 min, ou com a tela dormindo/Mac bloqueado, a câmera fecha e abre 1,5 s a cada
8 s para ver se você voltou. Duas conferências vendo alguém = a mão volta.

**Aprende com você (machine learning):** cada dedo e a “intenção de gesto” saem de modelos treinados com 100 mil
mãos simuladas de pessoas diferentes (digitando, bebendo, segurando xícara ou celular, com isqueiro, fumando, mexendo
no cabelo). Mão ocupada com essas coisas não mexe o cursor. Cada gesto que dá certo ensina o modelo, e de tempos em
tempos o Mac retreina sozinho com o simulador + os seus exemplos, aceitando só o que não piora. Os zooms também se
ajustam à velocidade das suas mãos. Tudo fica no seu Mac (`~/Library/Application Support/AirGesture/aprendizado.json`).

**Menu da mão:** Ligar/Desligar, mão principal, rolagem com 2 dedos, “agarrar e jogar”, freio perto de botões,
modo econômico (MacBook Air), permissões e ajuda.

### Gestos estilo visionOS (em breve / atrás de opção)

> Rascunho da 2.0 — **ainda não estão no app**. Vêm do N.O.A.H. (Fases 2–4) e vão chegar desligados, atrás de uma
> opção no menu, até serem testados com a mão de verdade. Nomes e detalhes podem mudar.

| Gesto (planejado) | O que fará |
|---|---|
| Olhar/apontar + pinça curta | tocar no alvo (clique), com o cursor “grudado” no alvo mais provável (mapa de alvos) |
| Pinça segurada + mover | arrastar / rolar direto o conteúdo (como no Vision Pro), sem os dois dedos para cima/baixo |
| Pinça com as duas mãos, afastar / juntar | zoom (já existe; ganha o estilo visionOS) |
| Pinça segurada + girar a mão | girar (fotos, mapas) |
| Palma virada para cima + pinça | abrir a Central de Controle / ações rápidas |
| Pinça + puxar para o lado | voltar / avançar (navegação) |

O **mapa de alvos** (Fase 3) troca a pergunta à Acessibilidade a cada movimento por um mapa dos botões e fileiras da
tela, montado aos poucos e só por LEITURA (o app nunca liga `AXEnhancedUserInterface` nem mexe nos outros apps).

## Desempenho no MacBook Air

O **Modo econômico (MacBook Air)** vem **ligado** (menu › *Modo econômico (MacBook Air)*). Ele deixa o Air Gesture
leve num Mac sem ventoinha:

- **Quadros conforme o uso:** 60 por segundo com a mão comandando (pinça, arrasto, rolagem), 30 com a mão à vista sem
  comandar e 15 sem mão. Sobe na hora; desce um degrau por vez, só depois de 1,5 s (60 → 30) ou 3 s (30 → 15) com
  menos uso — parar a mão por um instante não derruba a taxa. A câmera também cai para 30 quando o Vision lê 30 ou menos.
- **Só em volta da mão:** com a mão principal travada, o Vision procura só numa região em volta dela e só 1 mão. Uma
  vez por segundo olha a imagem inteira procurando 2 mãos (o zoom com as duas mãos e a troca de mão continuam
  funcionando; vista a segunda mão, fica com 2 mãos por 2 s).
- **Calor e energia:** com o Mac *quente* (`thermalState` “fair”) o teto é 30 quadros/s; *muito quente* (“serious” ou
  “critical”), 15. Com **Modo de Pouca Energia** ligado, no máximo 30. O menu mostra a taxa lida e “(calor/energia)”
  quando o teto está segurando.
- **Ímãs mais baratos:** a fileira/janela debaixo do cursor é guardada e reaproveitada enquanto o cursor fica nela;
  a Acessibilidade é consultada no máximo ~3×/s, com tempo de resposta curto, e um app que demora a responder fica 2 s
  sem ser consultado.

Desligado, o app volta ao comportamento da 1.8 (60 quadros/s, 2 mãos, imagem inteira, sem teto térmico).

## Compilar

Precisa do Xcode 16 ou mais novo (Swift 6).

```bash
swift build -c release        # compila
swift test                    # testes
./scripts/build-app.sh        # gera dist/Air Gesture.app e dist/AirGesture-<versão>.dmg
```

O `build-app.sh` faz um binário universal (arm64 + x86_64), monta o `.app`, assina e cria o DMG com `hdiutil`.

- Sem variáveis: assinatura **ad-hoc** (quem baixar precisa do *botão direito › Abrir* na primeira vez).
- `SIGN_IDENTITY="Developer ID Application: …"`: assina com Developer ID e *hardened runtime*
  (`Resources/AirGesture.entitlements` libera a câmera).
- `SIGN_IDENTITY=… NOTARY_PROFILE=<perfil>`: também envia para a notarização da Apple e grampeia o DMG
  (perfil criado antes com `xcrun notarytool store-credentials`). Com isso o app abre sem aviso nenhum.
  Developer ID e notarização exigem a conta paga do Apple Developer Program.

Núcleo em dia com o N.O.A.H.: `./scripts/sync-core.sh --check <repo N.O.A.H.> <commit>` lista o que divergiu (só
lê); `./scripts/sync-core.sh <pasta Services>` copia de novo as cópias exatas (os arquivos adaptados são portados à mão).

Ícone: `swift scripts/make-icon.swift` gera `Resources/AppIcon.icns` de novo.

## Como funciona

```
câmera (AVCaptureSession, até 60 qps)
  → LightEngine (modo econômico: 60/30/15 qps, recorte em volta da mão, teto térmico)
  → Vision (VNDetectHumanHandPoseRequest, 1 mão no recorte ou até 2 mãos na imagem inteira)
  → HandLock (escolhe a mão que controla)
  → AirGestureSession
       ├─ AirGestureEngine  (cursor: filtro One Euro adaptativo, filtro de tremor, trava de repouso, pinça, punho)
       ├─ TargetBrake (freio perto de alvos; o que há debaixo do cursor vem da Acessibilidade)
       ├─ TiltScrollController (rolagem pela direção dos 2 dedos)
       └─ ClickCounter (clique duplo/triplo nativo)
  → CGEvent numa fila serial (a ordem desce → arrasta → sobe é mantida)
```

Tudo é medido em **tempo** (segundos) e em **palmas** (punho → base do dedo médio), nunca em quadros nem em pixels
da imagem: o mesmo gesto vale a 30 e a 120 qps, perto ou longe da câmera.

| Pasta | O quê |
|---|---|
| `Sources/AirGestureKit/Core/` | núcleo puro (sem câmera, sem AppKit) |
| `Sources/AirGestureKit/Session/` | junta núcleo, rolagem e cliques num quadro só (pura, testada) |
| `Sources/AirGestureKit/App/` | câmera + Vision, eventos do sistema, permissões, menu |
| `Tests/AirGestureKitTests/` | testes unitários, simulação de 2 mãos e 50 mil sessões simuladas |

### Testes

`swift test` roda tudo sem tocar na câmera nem no cursor de verdade (os eventos ficam na memória):

- testes unitários do núcleo e da sessão do app;
- **50 mil sessões simuladas** de uma mão (perfis diferentes de pessoa, tremor, distância, 30–120 qps);
- **10 mil sessões de duas mãos** (a outra mão atrapalhando, trocando, cruzando).

Para rodar mais rápido: `swift test -c release -Xswiftc -enable-testing`.
