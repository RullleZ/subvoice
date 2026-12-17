import Foundation

public struct AuditionQuote: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let text: String
    public let source: String
    public let role: TTSEngine.RoleType
    public let speaker: String
    
    public var displayTitle: String {
        return "\(source) • \(speaker)"
    }
}

public enum AuditionQuotesCatalog {
    public static let all: [AuditionQuote] = [
        // MARK: - GTA 6 & GTA Series
        AuditionQuote(
            text: "Единственный способ выбраться отсюда живыми — держаться вместе. Доверяешь мне?",
            source: "GTA 6",
            role: .female,
            speaker: "Лусия"
        ),
        AuditionQuote(
            text: "Мы через столько прошли, Лусия. Назад пути уже нет, только вперёд.",
            source: "GTA 6",
            role: .male,
            speaker: "Джейсон"
        ),
        AuditionQuote(
            text: "Каждый день ты забываешь тысячу мелочей. Пусть это будет одна из них.",
            source: "GTA 5",
            role: .male,
            speaker: "Майкл Де Санта"
        ),
        AuditionQuote(
            text: "Выжить — это не победа, парень. Это просто значит, что ты ещё не сдох!",
            source: "GTA 5",
            role: .male,
            speaker: "Тревор Филипс"
        ),
        AuditionQuote(
            text: "Чёрт, опять всё сначала. Худший район в мире, но дом родной.",
            source: "GTA San Andreas",
            role: .male,
            speaker: "Карл Джонсон (CJ)"
        ),
        AuditionQuote(
            text: "Ты выбрал не тот дом, приятель!",
            source: "GTA San Andreas",
            role: .male,
            speaker: "Биг Смоук"
        ),
        AuditionQuote(
            text: "В Вайс-Сити никому нельзя верить, кроме пистолета в твоей кобуре.",
            source: "GTA Vice City",
            role: .male,
            speaker: "Томми Версетти"
        ),
        AuditionQuote(
            text: "Следуйте за Лусией к заброшенному мотелю на побережье Вайс-Сити.",
            source: "GTA 6 (Подсказка)",
            role: .narrator,
            speaker: "Диктор миссии"
        ),
        
        // MARK: - Культовое кино
        AuditionQuote(
            text: "Вот скажи мне, американец, в чём сила? Разве в деньгах? Я вот думаю, что сила в правде. У кого правда — тот и сильней.",
            source: "Брат 2",
            role: .male,
            speaker: "Данила Багров"
        ),
        AuditionQuote(
            text: "Ты приходишь и просишь что-то у меня, но делаешь это без уважения. Ты даже не называешь меня Крёстным отцом.",
            source: "Крёстный отец",
            role: .male,
            speaker: "Дон Корлеоне"
        ),
        AuditionQuote(
            text: "Лишь утратив всё до конца, мы обретаем истинную свободу.",
            source: "Бойцовский клуб",
            role: .male,
            speaker: "Тайлер Дёрден"
        ),
        AuditionQuote(
            text: "Не пытайся согнуть ложку. Это невозможно. Вместо этого пойми главное: ложки не существует.",
            source: "Матрица",
            role: .female,
            speaker: "Пифия / Мальчик"
        ),
        AuditionQuote(
            text: "Любовь — это единственное доступное нам чувство, способное выйти за пределы времени и пространства.",
            source: "Интерстеллар",
            role: .female,
            speaker: "Амелия Брэнд"
        ),
        AuditionQuote(
            text: "А теперь, если вы не возражаете, я вернусь домой и получу сердечный приступ.",
            source: "Криминальное чтиво",
            role: .male,
            speaker: "Винсент Вега"
        ),
        AuditionQuote(
            text: "I'll be back. Я вернусь.",
            source: "Терминатор",
            role: .male,
            speaker: "T-800"
        ),
        AuditionQuote(
            text: "Никогда не недооценивай предсказуемость человеческой тупости.",
            source: "Большой куш",
            role: .narrator,
            speaker: "Тони Пуля в зубах"
        ),
        
        // MARK: - Игры и литература
        AuditionQuote(
            text: "Зло — это зло, Стрегобор. Меньшее, большее, среднее — всё едино. Если приходится выбирать между одним злом и другим, я предпочитаю не выбирать вовсе.",
            source: "Ведьмак",
            role: .male,
            speaker: "Геральт из Ривии"
        ),
        AuditionQuote(
            text: "Проснись, самурай. Время сжечь этот город дотла.",
            source: "Cyberpunk 2077",
            role: .male,
            speaker: "Джонни Сильверхенд"
        ),
        AuditionQuote(
            text: "Рукописи не горят.",
            source: "Мастер и Маргарита",
            role: .male,
            speaker: "Воланд"
        ),
        AuditionQuote(
            text: "Никогда и ничего не просите! Никогда и ничего, и в особенности у тех, кто сильнее вас. Сами предложат и сами всё дадут!",
            source: "Мастер и Маргарита",
            role: .male,
            speaker: "Воланд"
        ),
        AuditionQuote(
            text: "Да, человек смертен, но это было бы ещё полбеды. Плохо то, что он иногда внезапно смертен, вот в чём фокус!",
            source: "Мастер и Маргарита",
            role: .narrator,
            speaker: "Воланд"
        ),
        AuditionQuote(
            text: "Война. Война никогда не меняется.",
            source: "Fallout",
            role: .narrator,
            speaker: "Рассказчик"
        ),
        AuditionQuote(
            text: "Нужный человек не в том месте может перевернуть мир.",
            source: "Half-Life 2",
            role: .narrator,
            speaker: "G-Man"
        )
    ]
    
    public static func randomQuote() -> AuditionQuote {
        return all.randomElement() ?? all[0]
    }
}
