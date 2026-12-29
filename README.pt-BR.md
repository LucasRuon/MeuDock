[English](README.md) | **Português**

# MeuDock

Um dock para macOS que faz coisas: ele assume o lugar do Dock da Apple e traz widgets, temas e avisos. Feito em Swift, com SwiftUI e AppKit.

<img src="docs/images/pt-BR/dock.png" alt="O dock do MeuDock, com ícones de apps e widgets ativos na parte de baixo da tela" width="100%">

## O que é

O MeuDock é um dock só seu, com seus apps e pastas, e widgets que mostram informações e agem sobre elas sem abrir outro app. Enquanto ele está aberto, o Dock da Apple sai da frente, e volta quando você sai.

É um projeto independente, inspirado em apps de dock para macOS, sem vínculo com nenhum deles. A interface existe em inglês e em português: o MeuDock usa a que vier primeiro na lista de idiomas do Mac, e o inglês quando nenhuma das duas está lá.

## Recursos

**O dock**

- Apps fixados e abertos, pastas e a Lixeira, com ampliação, contadores, prévias de janela e janelas minimizadas
- Embaixo, à esquerda ou à direita, em uma tela ou em várias, com opção de se esconder sozinho
- Perfis de navegador fixados ao lado dos apps
- Conjuntos do dock: grupos salvos de apps e widgets, trocados por um atalho, com conjuntos prontos para saúde, trabalho, design, desenvolvimento, estudo, criação e casa

**Widgets**

- **Tempo e organização:** relógio, clima (Open-Meteo), calendário, lembretes, próxima reunião, timers e blocos de foco, água
- **Mídia e som:** o que está tocando, com letra sincronizada (LRCLIB), volume e aparelhos, volume e equalizador por app (macOS 14.2 ou mais novo), memos de voz
- **Busca e arquivos:** busca na web, busca de arquivos, arquivos recentes, bandeja de arquivos, AirDrop, links
- **Ferramentas:** histórico da área de transferência, terminal, nota rápida, conta-gotas, captura de tela, conversor de unidades, emoji, atalhos do sistema e trava do teclado, manter acordado, alternador de apps, Atalhos da Apple
- **Sistema:** CPU, memória, rede, bateria e armazenamento
- **Trabalho:** e-mails não lidos, contatos, contribuições do GitHub e GitHub Actions
- **Seus próprios widgets:** uma pasta com um `widget.json`, que roda um comando ou mostra uma página web, e que scripts atualizam com o comando `meudock`

![A galeria de widgets, com uma amostra de cada um](docs/images/pt-BR/widgets.png)

![O painel do calendário aberto acima do dock, com o mês e os próximos eventos](docs/images/pt-BR/calendar.png)

**Agentes de IA**

- Sessões do Claude Code, Codex, Cursor, Copilot, Gemini e Antigravity: o que cada uma está fazendo, com aviso quando termina ou precisa de você
- Aprovações do Claude Code e do Codex, e perguntas do Claude Code, podem ser respondidas pelo dock
- Limites de uso de Claude, Codex, Cursor, Copilot, Grok, Cline, Z.ai, OpenCode e Antigravity, e os tokens do dia do Claude Code e do Codex

![O painel de agentes aberto acima do dock, com as sessões dos agentes de IA e o estado de cada uma](docs/images/pt-BR/agents.png)

**Visual**

- Quatorze temas, do vidro do sistema a cenas animadas
- Pacotes de ícones prontos, pacotes próprios e um editor de ícones
- Mascotes que andam sobre o dock: um gato, um drone e o Papai Noel

![A galeria de temas, com uma amostra de cada tema do dock](docs/images/pt-BR/themes.png)

**Seletor de janelas**

- Um seletor opcional que lista janelas em vez de apps, no ⌥Tab ou no lugar do ⌘Tab, em seis estilos

## Instalação

Há três caminhos para instalar o MeuDock. Todos pedem macOS 14 ou mais novo, num Mac com Apple Silicon.

### Terminal

```bash
curl -fsSL https://github.com/LucasRuon/MeuDock/releases/latest/download/install.sh | bash
```

O script baixa a versão mais recente, confere o SHA-256 e a assinatura, encerra um MeuDock aberto para o Dock da Apple voltar, troca o app e o abre. Se o app novo tiver uma assinatura diferente da do que você tem, como um que você mesmo compilou, o script também limpa as permissões do MeuDock e avisa.

### .dmg

Baixe o `.dmg` da [versão mais recente](https://github.com/LucasRuon/MeuDock/releases/latest), abra e arraste o MeuDock para a pasta Aplicativos.

O MeuDock não é notarizado pela Apple, por isso o macOS se recusa a abri-lo na primeira vez quando você baixa o `.dmg` pelo navegador. Tente abrir uma vez e depois libere em **Ajustes do Sistema › Privacidade e Segurança › Abrir Mesmo Assim**. Ou retire a marca de download e abra o app de novo:

```bash
xattr -dr com.apple.quarantine /Applications/MeuDock.app
```

### Compilar o código

Para compilar, você também precisa do Xcode 26 ou mais novo. Numa cópia do código, rode:

```bash
./scripts/build-app.sh --install
```

O script compila o app, assina, encerra um MeuDock que esteja aberto, atualiza o `/Applications/MeuDock.app` no lugar e o abre. Se essa cópia já for deste commit ou de um mais novo, o script avisa e não faz nada. Ele assina com a sua identidade "Apple Development" quando ela existe e, quando não existe, de forma ad-hoc. Com a assinatura ad-hoc, o macOS pode pedir as permissões de novo a cada compilação. Sem `--install`, o app fica em `build/MeuDock.app`.

## Primeira abertura

Abra o MeuDock pela pasta Aplicativos. Na primeira vez, ele:

- traz os apps e as pastas do Dock da Apple
- esconde o Dock da Apple (dá para desligar no tour ou nos Ajustes)
- mostra um tour curto de boas-vindas: tema, widgets, permissões, seletor de janelas e abertura ao iniciar sessão

O MeuDock não mostra um ícone próprio no Dock. Abra os Ajustes pelo ícone da barra de menus ou com o botão direito no dock.

## Permissões

O MeuDock só pede uma permissão quando você usa o recurso que precisa dela, ou quando aperta o botão dela no tour de boas-vindas ou em Ajustes › Permissões.

| Permissão | Para que serve |
|---|---|
| Acessibilidade | Listar, focar, minimizar e fechar janelas, manter as janelas maximizadas acima do dock, ler contadores, as teclas de volume e brilho e a trava do teclado |
| Gravação de Tela | Imagens das janelas nas prévias e no efeito de minimizar, e capturas de tela |
| Monitoramento de Entrada | O seletor de janelas, o efeito de minimizar no ⌘M e o indicador de brilho |
| Calendário | Os widgets de calendário e de próxima reunião |
| Lembretes | O widget de lembretes |
| Contatos | O widget de contatos |
| Microfone | Gravar memos de voz |
| Gravação do áudio do sistema | Mudar o volume de um só app. Nada é gravado nem enviado |
| Bluetooth | Ligar e desligar o Bluetooth no widget de atalhos |
| Automação (Finder, Mail, Música, Spotify) | Esvaziar a Lixeira, contar os e-mails não lidos e controlar a reprodução pelo menu do dock |
| Pastas Downloads, Mesa e Documentos | Arquivos recentes, busca de arquivos e histórico de capturas |

Outros pedidos podem aparecer: notificações, se você ligar os avisos como notificações do macOS; acesso a dados de outro app, se você fixar perfis de navegador ou abrir o menu de um navegador no dock; e acesso ao Keychain, se o widget de uso de IA ler o login que outra ferramenta guardou lá.

Conectar um agente de IA acrescenta hooks ao arquivo de ajustes dele, ao lado dos que já existem, com uma cópia feita antes de cada mudança. Desconectar tira só os do MeuDock.

## Como o Dock da Apple volta

Para esconder o Dock da Apple, o MeuDock liga a ocultação automática dele com uma espera muito longa. Ele também encolhe o Dock da Apple, desliga a ampliação dele e o põe na borda do MeuDock, para que no Mission Control ele fique atrás da barra do MeuDock. Antes, os seus ajustes anteriores são guardados em `~/Library/Application Support/MeuDock/`, e tudo isso é devolvido:

- quando você sai, em **Sair e voltar ao Dock da Apple**
- quando o processo recebe SIGTERM, SIGINT ou SIGHUP
- por um processo vigia, se o MeuDock travar ou for encerrado à força
- quando você desliga **Esconder o Dock da Apple** nos Ajustes

Se ainda assim o Dock não voltar, rode:

```bash
/Applications/MeuDock.app/Contents/MacOS/MeuDock --restore-native-dock
```

## Privacidade

O MeuDock não tem conta, métricas nem servidor próprio. O que ele guarda fica no seu Mac, e a rede é usada só para o seguinte:

- **Atualizações:** uma vez por dia ele pergunta ao GitHub qual é a versão mais recente. Você pode desligar em Ajustes › Sobre.
- O **clima** consulta o Open-Meteo sobre a cidade que você escolheu, e as **letras** enviam ao LRCLIB o artista e o título da música que está tocando.
- O widget **Links** busca os ícones nos sites que você salva, e os widgets do **GitHub** consultam o GitHub com o seu acesso.
- O **uso de IA** não lê nada até você escolher um provedor. Para cada um que você escolher, ele lê o acesso que a ferramenta guarda neste Mac (Chaves ou arquivos dela) e consulta o limite no serviço: Anthropic, ChatGPT, Cursor, GitHub, Grok, Cline, Z.ai, OpenCode ou Antigravity.
- **Os seus widgets** podem usar a rede depois que você autorizar.

O histórico da área de transferência vem desligado até você ligar. Ele fica no seu Mac, sem criptografia própria, e ignora o que os gerenciadores de senhas marcam como sigiloso.

## Atualizar e desinstalar

Para atualizar, rode de novo o comando do Terminal da [Instalação](#instalação), ou troque o app pelo do `.dmg` mais recente.

Para desinstalar:

1. Desconecte os seus agentes de IA nos Ajustes, para que os hooks deles sejam removidos.
2. Desligue a abertura no login e remova o comando `meudock`, se você o instalou.
3. Saia em **Sair e voltar ao Dock da Apple**.
4. Apague o `/Applications/MeuDock.app`.
5. Para apagar também os seus dados, rode:

```bash
rm -rf ~/Library/Application\ Support/MeuDock
defaults delete com.lucasruon.MeuDock
tccutil reset All com.lucasruon.MeuDock
```

Se o app já foi apagado e o Dock da Apple continua escondido, isto devolve a ele os ajustes padrão da Apple:

```bash
defaults delete com.apple.dock autohide-delay
defaults delete com.apple.dock autohide
defaults delete com.apple.dock tilesize
defaults delete com.apple.dock magnification
defaults delete com.apple.dock orientation
killall Dock
```

## Compilar e testar

Rode os comandos na raiz do código. Os testes unitários compilam o app. As verificações em Python só precisam da biblioteca padrão, menos o `site_test.py`, que precisa do Playwright para Python com o Chromium.

```bash
./scripts/build-app.sh                  # compila e assina o build/MeuDock.app
swift test                              # testes unitários
python3 Tests/scripts/run_tests.py      # testes unitários, falha se algum sumiu
python3 scripts/check-strings.py        # traduções e idioma do código
python3 Tests/scripts/check_strings_test.py
python3 Tests/scripts/readme_test.py    # os dois READMEs
bash Tests/scripts/language-selection.sh
python3 Tests/scripts/signing_test.py -v
python3 Tests/scripts/release_test.py -v
python3 Tests/scripts/install_test.py -v
python3 Tests/scripts/dmg_test.py -v
python3 Tests/scripts/site_test.py -v    # o site num navegador
./scripts/make-dmg.sh                   # exige o certificado de assinatura MeuDock
```

## Licenças

O código próprio do MeuDock está sob a [licença MIT](LICENSE). Os componentes de terceiros mantêm as licenças deles.

| Componente | Licença | Usado em |
|---|---|---|
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) | MIT | O widget de terminal |
| [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) | BSD-3-Clause | Ler o que está tocando |
| Voulum (código adaptado) | MIT | Volume e equalizador por app |
| Chakra Petch, Jersey 15, Space Grotesk, Zen Kaku Gothic New | SIL Open Font License 1.1 | Fontes dos temas |

Os textos das licenças vão dentro do app. O site usa Bagel Fat One e Onest (SIL Open Font License 1.1), com as licenças em `site/fonts/`.
