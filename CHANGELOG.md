# Changelog

## 2.0.0-beta — não publicada

- **Modo econômico (MacBook Air)**, ligado por padrão (menu): Vision a 60/30/15 quadros/s conforme o uso, com
  histerese; recorte em volta da mão travada (`regionOfInterest`) e 1 mão por quadro, com varredura de 2 mãos 1×/s;
  teto pelo calor (`ProcessInfo.thermalState`) e pelo Modo de Pouca Energia; câmera a 30 quando o Vision lê ≤ 30.
- **Ímãs mais leves:** leituras da fileira e da janela guardadas e reaproveitadas com o cursor dentro delas, limite de
  taxa, teto curto por mensagem da Acessibilidade e pausa de 2 s quando o app demora; só leitura. Ponto de extensão
  (`SnapTargetSource`) para o mapa de alvos.
- `scripts/sync-core.sh --check <repo> <commit>`: confere o núcleo contra o N.O.A.H. sem mudar nada; a cópia não
  sobrescreve mais o `GestureDriveMouse` (adaptado).
- README: rascunho dos gestos estilo visionOS (em breve, atrás de opção) e “Desempenho no MacBook Air”.
- Testes novos: regulador térmico, histerese de fps, portão de quadros, recorte, cache dos ímãs.

## 1.8.0

- Pinça no canto da janela + arrastar = redimensionar direto pela Acessibilidade.
