/// The Portuguese texts the tests expect. The language checker exempts this whole file.
enum PortugueseSamples {
    static let aboutPrefix = "Um projeto independente"
    static let countdown = "Contagem regressiva"
    static let repositoryActions = "Actions do repositório"

    /// Portuguese letters and words that must not appear in anything shown in English.
    static let pattern = "[áàâãéêíóôõúçÁÀÂÃÉÊÍÓÔÕÚÇ]"
        + "|(?i)(?<!\\.)\\b(que|para|uma|dos|sem|quando|de|do|da|com|na|nome|dias?|datas|lista|linha|texto|cor|pasta|rodando|passou|"
        + "falhou|pulada|configurar|preencha|instale|confira|exemplo|trabalho|casa|reuniao)\\b"

    /// The texts of the eight demo sets as Portuguese shows them.
    static let demoTexts: [String: [String]] = [
        "calendar": ["Casa", "Trabalho",
                     "Reunião de produto", "Trabalho", "Sala 2", "Almoço com a Ana", "Casa", "Revisar o MeuDock", "Trabalho",
                     "Aniversário do Pedro", "Aniversários", "Dentista", "Casa", "Rua Augusta, 120", "Planejamento", "Trabalho",
                     "Cinema", "Casa", "Viagem", "Casa"],
        "meeting": ["Daily do time", "Trabalho", "https://meet.google.com/abc-defg-hij",
                    "Revisão do plano com a Ana", "Trabalho", "https://exemplo.zoom.us/j/123456789",
                    "Dentista", "Pessoal",
                    "1:1 com o Bruno", "Trabalho", "https://teams.microsoft.com/l/meetup-join/19%3ameeting/0?context=x"],
        "reminders": ["Lembretes", "Mercado",
                      "Pagar a conta de luz", "Lembretes", "Ligar para o contador", "Lembretes", "Comprar café", "Mercado",
                      "Levar o carro na revisão", "Lembretes", "Ler o capítulo 3", "Lembretes", "Do livro de Swift"],
        "contacts": ["Ana Souza", "celular", "casa", "ana@exemplo.com", "Bruno Lima", "celular",
                     "Carla Mendes", "Estúdio Mendes", "casa", "carla@exemplo.com",
                     "Diego Rocha", "celular", "casa", "diego@exemplo.com", "Eduarda Alves", "celular",
                     "Felipe Nogueira", "celular", "casa", "felipe@exemplo.com"],
        "mail": ["iCloud", "Trabalho",
                 "Ana Souza <ana@exemplo.com>", "Proposta revisada para quinta", "Trabalho",
                 "GitHub <noreply@github.com>", "[MeuDock] PR aberto: F5.3", "iCloud",
                 "Banco <avisos@banco.com>", "Sua fatura fechou", "iCloud",
                 "Bruno <bruno@exemplo.com>", "Re: horário da reunião", "Trabalho"],
        "github": ["exemplo", "exemplo/app", "exemplo/site", "exemplo/api",
                   "CI", "Corrige o login com e-mail", "main", "CI", "Tela de ajustes nova", "fase-nova",
                   "Release", "v2.4.0", "main",
                   "Deploy", "Atualiza a página de preços", "fase-nova", "Deploy", "Fotos novas", "main",
                   "Testes", "Cache das consultas", "main", "Testes", "Limite por cliente", "fase-nova"],
        "ai": ["Sessão de 5 h", "Semana", "Semana · Opus",
               "Do último uso do Codex, há 30 min.", "Semana",
               "Plano do mês", "US$ 5,40 de US$ 20,00",
               "Pedidos premium", "24 de 300"],
        "agents": ["Adicione um campo de busca na barra lateral", "Comando", "Arrume o rodapé",
                   "Pronto: o rodapé agora fica colado embaixo.",
                   "Qual cor para o botão principal?", "Cor", "Azul", "A cor de destaque do sistema",
                   "Verde", "Combina com o logo"],
    ]
    /// Second line of the scripts that earlier versions wrote for the editor's templates.
    static let scriptHeaders = [
        "actionsLatest": "# Gerado pelo MeuDock: a última execução do Actions de $MEUDOCK_REPO.",
        "actionsAll": "# Gerado pelo MeuDock: a situação de cada workflow do Actions de $MEUDOCK_REPO.",
        "site": "# Gerado pelo MeuDock: confere se $MEUDOCK_URL responde e em quanto tempo.",
    ]
}
