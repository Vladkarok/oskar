.pragma library

// The UI string table: every word the panel draws as chrome —
// tooltips, accessible names, settings labels and hints, status lines —
// lives here behind an id, carried in the three languages we ship. The
// panel's QML holds no English of its own; what it draws is
// UiStrings.tr(id, lang). Keymap-derived text (cap glyphs, layout titles,
// the catalogue's emoji names) is data, not chrome, and never passes
// through here.
//
// The language is the ACTIVE LAYOUT with an override on top — the
// searchPlaceholder mechanism (EmojiPage.js) generalised:
// "auto" (the default) answers uk for a ua layout, ru for ru, English
// for everything else; the settings row pins a language only when the
// seat carries its layout (Auto and English always, ru/uk only when
// installed). A language we do not ship reads as English rather than a
// guess, exactly like the placeholder always did for a custom code.
//
// The table is data and fails loudly: an id that is absent or empty
// throws, so a typo'd call site dies in the offscreen suite
// (tests/ui-strings.qml resolves every UiStrings.tr("…") literal in the
// QML) instead of rendering a blank at first hover in production.
// Substitution is Qt's qsTr idiom — "%1", "%2" filled in order.

// The Italian draft is withdrawn until it is proofread: its strings live in
// docs/archive/UiStrings.it.draft.js (private, one object keyed by id) and return
// here as a fourth `it:` entry per id once the owner has read them.
var LANGUAGES = ["en", "ru", "uk"]

var STRINGS = {
    // ---- the header's status lines ----
    "hint.clipboardGone": {
        en: "Clipboard content is no longer available",
        ru: "Содержимое буфера обмена больше недоступно",
        uk: "Вміст буфера обміну більше недоступний"
    },
    "hint.pickRefused": {
        en: "Too many picks in a row — try again in a moment",
        ru: "Слишком много быстрых выборов — попробуйте ещё раз через мгновение",
        uk: "Забагато швидких виборів — спробуйте ще за мить"
    },
    "hint.pickFailed": {
        en: "The pick did not go through — try again in a moment",
        ru: "Выбор не прошёл — попробуйте ещё раз через мгновение",
        uk: "Вибір не пройшов — спробуйте ще за мить"
    },
    // The paste chip's label for content a password manager marked
    // secret: never read, so never previewed.
    // The chip at rest names the kind and the size, never the content.
    // "%1 characters" is phrased per language so one form serves every
    // count (ru/uk "символов: %1").
    "paste.textCount": {
        en: "Paste text · %1 characters",
        ru: "Вставить текст · символов: %1",
        uk: "Вставити текст · символів: %1"
    },
    "paste.textOne": {
        en: "Paste text · 1 character",
        ru: "Вставить текст · 1 символ",
        uk: "Вставити текст · 1 символ"
    },
    "paste.textAtLeast": {
        en: "Paste text · %1+ characters",
        ru: "Вставить текст · символов: %1+",
        uk: "Вставити текст · символів: %1+"
    },
    "paste.hidden": {
        en: "Hidden content",
        ru: "Скрытое содержимое",
        uk: "Прихований вміст"
    },
    "hint.pasteBusy": {
        en: "Paste did not start — try again in a moment",
        ru: "Вставка не началась — попробуйте ещё раз через мгновение",
        uk: "Вставка не почалася — спробуйте ще за мить"
    },
    // A paste into the panel's own field (the emoji search, a colour
    // field) when the clipboard holds no readable text: an image, or
    // content a password manager marked secret.
    "hint.pasteTextOnly": {
        en: "Only text pastes here",
        ru: "Сюда вставляется только текст",
        uk: "Сюди вставляється лише текст"
    },
    "hint.dictationFailed": {
        en: "Dictation command failed",
        ru: "Команда диктовки не сработала",
        uk: "Команда диктування не спрацювала"
    },
    "hint.retryFailed": {
        en: "Could not start oskar.service",
        ru: "Не удалось запустить oskar.service",
        uk: "Не вдалося запустити oskar.service"
    },
    "hint.wlClipboardMissing": {
        en: "Install wl-clipboard to copy or insert emoji",
        ru: "Установите wl-clipboard для вставки эмодзи",
        uk: "Встановіть wl-clipboard для вставки емодзі"
    },
    "hint.langMenuBlocked": {
        en: "Close the open page first — then switch language",
        ru: "Сначала закройте открытую страницу — потом смените язык",
        uk: "Спочатку закрийте відкриту сторінку — потім змініть мову"
    },
    "hint.needsUpdate": {
        en: "oskar.service needs updating",
        ru: "oskar.service требует обновления",
        uk: "oskar.service потребує оновлення"
    },
    "hint.notInstalled": {
        en: "oskar.service is not installed",
        ru: "oskar.service не установлен",
        uk: "oskar.service не встановлено"
    },
    "hint.notRunning": {
        en: "oskar.service is not running",
        ru: "oskar.service не работает",
        uk: "oskar.service не запущено"
    },
    "hint.keymapUnavailable": {
        en: "Keymap unavailable — typing is paused until the layout loads",
        ru: "Раскладка недоступна — ввод приостановлен до загрузки раскладки",
        uk: "Розкладка недоступна — введення призупинено до завантаження розкладки"
    },
    "hint.shareFailed": {
        en: "Layout sync with the compositor failed — apps may flip layouts until the next switch",
        ru: "Не удалось синхронизировать раскладку с композитором — в приложениях раскладка может сбиваться до следующего переключения",
        uk: "Не вдалося синхронізувати розкладку з композитором — у застосунках розкладка може збиватися до наступного перемикання"
    },
    "hint.saveFailed": {
        en: "Settings were not saved — check free space and permissions",
        ru: "Настройки не сохранены — проверьте свободное место и права",
        uk: "Налаштування не збережено — перевірте вільне місце та права"
    },
    // The dependency banner's button runs `omarchy pkg add hyprland` in a
    // terminal: its words say that it installs a package.
    "banner.deps.fetching": {
        en: "Installing the hyprland package\u2026",
        ru: "Устанавливаю пакет hyprland\u2026",
        uk: "Встановлюю пакет hyprland\u2026"
    },
    "banner.deps.missing": {
        en: "hyprctl is missing — the button installs the hyprland package",
        ru: "Нет hyprctl — кнопка установит пакет hyprland",
        uk: "Немає hyprctl — кнопка встановить пакет hyprland"
    },
    "banner.deps.busy": {
        en: "Busy\u2026",
        ru: "Занято\u2026",
        uk: "Зайнято\u2026"
    },
    "banner.deps.setup": {
        en: "Install package",
        ru: "Установить пакет",
        uk: "Встановити пакет"
    },
    "color.slider.hue": {
        en: "Hue",
        ru: "Тон",
        uk: "Тон"
    },
    "color.slider.sat": {
        en: "Sat",
        ru: "Нас",
        uk: "Нас"
    },
    "color.slider.val": {
        en: "Val",
        ru: "Ярк",
        uk: "Яскр"
    },
    "color.slider.red": {
        en: "Red",
        ru: "Красн",
        uk: "Черв"
    },
    "color.slider.green": {
        en: "Green",
        ru: "Зел",
        uk: "Зелен"
    },
    "color.slider.blue": {
        en: "Blue",
        ru: "Син",
        uk: "Син"
    },
    "hint.starting": {
        en: "Starting oskar.service…",
        ru: "Запуск oskar.service…",
        uk: "Запуск oskar.service…"
    },

    // ---- the header's action chips ----
    "action.copy": {
        en: "Copy",
        ru: "Копировать",
        uk: "Копіювати"
    },
    "action.retry": {
        en: "Retry",
        ru: "Повторить",
        uk: "Повторити"
    },

    // ---- bar chrome ----
    "tooltip.settings": {
        en: "Settings",
        ru: "Настройки",
        uk: "Налаштування"
    },
    "tooltip.closeKeyboard": {
        en: "Close keyboard",
        ru: "Закрыть клавиатуру",
        uk: "Закрити клавіатуру"
    },
    "tooltip.paste": {
        en: "Paste clipboard",
        ru: "Вставить из буфера",
        uk: "Вставити з буфера"
    },
    "access.paste": {
        en: "Paste",
        ru: "Вставить",
        uk: "Вставити"
    },
    "access.dictation": {
        en: "Dictation",
        ru: "Диктовка",
        uk: "Диктування"
    },
    "tooltip.dictation": {
        en: "Toggle dictation (%1)",
        ru: "Диктовка (%1)",
        uk: "Диктування (%1)"
    },
    // %1 is the layout's own title (keymap data, never translated here).
    "access.currentLayout": {
        en: "%1 (current)",
        ru: "%1 (текущая)",
        uk: "%1 (поточна)"
    },
    "access.switchTo": {
        en: "Switch to %1",
        ru: "Переключить на %1",
        uk: "Перемкнути на %1"
    },

    // ---- the settings card ----
    "settings.title": {
        en: "Settings",
        ru: "Настройки",
        uk: "Налаштування"
    },
    // The four sections' headers; a row's label is never repeated as one.
    "settings.section.general": {
        en: "GENERAL",
        ru: "ОБЩИЕ",
        uk: "ЗАГАЛЬНІ"
    },
    "settings.row.mode": {
        en: "Mode",
        ru: "Режим",
        uk: "Режим"
    },
    "mode.chip.tooltip": {
        en: "Toggle docked / floating",
        ru: "Закреплённая / плавающая",
        uk: "Закріплена / плаваюча"
    },
    "settings.mode.docked": {
        en: "Docked",
        ru: "Закреплена",
        uk: "Закріплена"
    },
    "settings.mode.floating": {
        en: "Floating",
        ru: "Плавающая",
        uk: "Плаваюча"
    },
    "settings.row.size": {
        en: "Size",
        ru: "Размер",
        uk: "Розмір"
    },
    // The override this whole module hangs off.
    // The segment labels beside it are language endonyms (English,
    // Русский, Українська) and stay fixed — a chooser's entries name
    // themselves, whatever the UI is speaking.
    "settings.row.language": {
        en: "Interface language",
        ru: "Язык интерфейса",
        uk: "Мова інтерфейсу"
    },
    "settings.lang.auto": {
        en: "Auto",
        ru: "Авто",
        uk: "Авто"
    },

    // ---- the input profile ----
    "settings.row.inputProfile": {
        en: "Pointer profile",
        ru: "Профиль ввода",
        uk: "Профіль введення"
    },
    "settings.profile.autoTouch": {
        en: "Auto (touch)",
        ru: "Авто (тач)",
        uk: "Авто (дотик)"
    },
    "settings.profile.auto": {
        en: "Auto",
        ru: "Авто",
        uk: "Авто"
    },
    "settings.profile.mouse": {
        en: "Mouse",
        ru: "Мышь",
        uk: "Миша"
    },
    "settings.profile.touch": {
        en: "Touch",
        ru: "Касание",
        uk: "Дотик"
    },
    "settings.section.emoji": {
        en: "EMOJI PAGE",
        ru: "СТРАНИЦА ЭМОДЗИ",
        uk: "СТОРІНКА ЕМОДЗІ"
    },
    "settings.row.emojiPicking": {
        en: "Emoji picking",
        ru: "Выбор эмодзи",
        uk: "Вибір емодзі"
    },
    // The pair names the behaviour after a pick, short enough for the
    // 70px segments the two-way control slices ("Оставить" is 58px at
    // fontBody; "Оставлять открытой" would not fit).
    "settings.emoji.keepOpen": {
        en: "Keep open",
        ru: "Оставить",
        uk: "Залишити"
    },
    "settings.emoji.close": {
        en: "Close",
        ru: "Закрыть",
        uk: "Закрити"
    },
    "settings.row.emojiPageSize": {
        en: "Emoji page size",
        ru: "Размер страницы эмодзи",
        uk: "Розмір сторінки емодзі"
    },
    // The free-drag ticket's row: whether the page can be dragged. The
    // segment pair names the behaviour, short enough for the two-way
    // control's ~70px slices ("Подвижна" is 58px-class at fontBody).
    "settings.row.emojiDrag": {
        en: "Emoji page dragging",
        ru: "Перетаскивание страницы",
        uk: "Перетягування сторінки"
    },
    "settings.emojiDrag.inPlace": {
        en: "In place",
        ru: "На месте",
        uk: "На місці"
    },
    "settings.emojiDrag.movable": {
        en: "Draggable",
        ru: "Подвижна",
        uk: "Рухома"
    },
    "settings.row.superMark": {
        en: "Super mark",
        ru: "Метка Super",
        uk: "Мітка Super"
    },
    // Omarchy, Windows and macOS are names; the word and the penguin
    // are ours to say.
    "settings.superMark.word": {
        en: "Word",
        ru: "Слово",
        uk: "Слово"
    },
    "settings.superMark.penguin": {
        en: "Penguin",
        ru: "Пингвин",
        uk: "Пінгвін"
    },
    "settings.row.sound": {
        en: "Key click sound",
        ru: "Звук нажатия",
        uk: "Звук натискання"
    },
    "settings.sound.unavailable": {
        en: "unavailable",
        ru: "недоступен",
        uk: "недоступний"
    },
    "settings.sound.missingFfmpeg": {
        en: "install ffmpeg",
        ru: "нужен ffmpeg",
        uk: "потрібен ffmpeg"
    },
    "settings.sound.missingMultimedia": {
        en: "install qt6-multimedia",
        ru: "нужен qt6-multimedia",
        uk: "потрібен qt6-multimedia"
    },
    "settings.section.dwell": {
        en: "DWELL",
        ru: "ЗАДЕРЖКА",
        uk: "ЗАТРИМКА"
    },
    "settings.row.dwellTyping": {
        en: "Dwell typing",
        ru: "Ввод по задержке",
        uk: "Ввід із затримкою"
    },
    "settings.row.dwellDelay": {
        en: "Dwell delay",
        ru: "Задержка ввода",
        uk: "Затримка вводу"
    },
    "settings.hint.dwellDelay": {
        en: "Hold the pointer over a key for this long (ms) to type; keep holding on marked keys to open extra characters. Chrome controls dwell at 1.5× delay",
        ru: "Задержите указатель на клавише на это время (мс) для ввода; держите дольше на отмеченных клавишах для доп. символов. Кнопки панели срабатывают за 1.5× задержки",
        uk: "Затримайте вказівник на клавіші на цей час (мс) для вводу; тримайте довше на позначених клавішах для дод. символів. Кнопки панелі спрацьовують за 1.5× затримки"
    },
    "settings.hint.dwellTouchDisabled": {
        en: "Paused while Touch input profile is active",
        ru: "Приостановлено, пока активен сенсорный профиль ввода",
        uk: "Призупинено, доки активний сенсорний профіль вводу"
    },
    "settings.section.appearance": {
        en: "APPEARANCE",
        ru: "ВНЕШНИЙ ВИД",
        uk: "ВИГЛЯД"
    },
    // The appearance section's first row: who answers the eight fields.
    "settings.row.look": {
        en: "Look",
        ru: "Вид",
        uk: "Вигляд"
    },
    "settings.look.theme": {
        en: "Omarchy theme",
        ru: "Тема Omarchy",
        uk: "Тема Omarchy"
    },
    "settings.look.custom": {
        en: "Custom",
        ru: "Свой",
        uk: "Власний"
    },
    "settings.hint.lookTheme": {
        en: "Colours, radii and the border come from the Omarchy theme",
        ru: "Цвета, радиусы и рамка берутся из темы Omarchy",
        uk: "Кольори, радіуси й рамка беруться з теми Omarchy"
    },
    "settings.row.keyRadius": {
        en: "Key radius",
        ru: "Радиус клавиш",
        uk: "Радіус клавіш"
    },
    "settings.hint.keyRadius": {
        en: "0–24 relative to M; 24 stays a circle at L and XL",
        ru: "0–24 относительно M; при L и XL 24 остаётся кругом",
        uk: "0–24 відносно M; на L і XL 24 лишається колом"
    },
    "settings.row.panelRadius": {
        en: "Panel radius",
        ru: "Радиус панели",
        uk: "Радіус панелі"
    },
    "settings.row.keyBackground": {
        en: "Key background",
        ru: "Фон клавиш",
        uk: "Фон клавіш"
    },
    "settings.row.controlKeyBackground": {
        en: "Control keys",
        ru: "Спецклавиши",
        uk: "Спецклавіші"
    },
    "settings.row.panelBackground": {
        en: "Panel background",
        ru: "Фон панели",
        uk: "Фон панелі"
    },
    "settings.row.textColor": {
        en: "Text colour",
        ru: "Цвет текста",
        uk: "Колір тексту"
    },
    "settings.row.accentColor": {
        en: "Active colour",
        ru: "Цвет активных элементов",
        uk: "Колір активних елементів"
    },
    "settings.row.panelBorder": {
        en: "Border",
        ru: "Рамка",
        uk: "Рамка"
    },
    "settings.row.borderColor": {
        en: "Border colour",
        ru: "Цвет границы",
        uk: "Колір рамки"
    },
    "settings.hint.hex": {
        en: "Hex fields accept #RGB / #RRGGBB (an alpha form too); the check or Enter commits the draft. Type with the keyboard; the square opens the colour editor.",
        ru: "Поля принимают #RGB / #RRGGBB (и с альфа-каналом); галочка или Enter применяет черновик. Вводите с клавиатуры; квадрат открывает редактор цвета.",
        uk: "Поля приймають #RGB / #RRGGBB (також із альфа-каналом); галочка або Enter застосовує чернетку. Уводьте з клавіатури; квадрат відкриває редактор кольору."
    },
    "settings.hint.hexOldQt": {
        en: "Typing hex values requires Qt 6.12.1+ and a shell restart; click a colour square to use the visual colour editor.",
        ru: "Текстовый ввод hex требует Qt 6.12.1+ и перезапуск оболочки; нажмите на квадрат цвета для визуального редактора.",
        uk: "Текстове введення hex потребує Qt 6.12.1+ і перезапуск оболонки; натисніть на квадрат кольору для візуального редактора."
    },
    // %1 is the store's own diagnostic (Config.js's parse error, English
    // by contract — it names the file and the bad key, near-technical
    // register); the sentence around it is chrome and translates.
    "settings.hint.configError": {
        en: "config.json: %1 — showing the last valid settings; fix the file to change them",
        ru: "config.json: %1 — показаны последние верные настройки; исправьте файл, чтобы изменить их",
        uk: "config.json: %1 — показано останні чинні налаштування; виправте файл, щоб їх змінити"
    },
    "settings.hint.stateError": {
        en: "state.json: %1 — showing the last valid state; fix the file to change it",
        ru: "state.json: %1 — показано последнее верное состояние; исправьте файл, чтобы изменить его",
        uk: "state.json: %1 — показано останній чинний стан; виправте файл, щоб його змінити"
    },
    "settings.resetAll": {
        en: "Reset all",
        ru: "Сбросить всё",
        uk: "Скинути все"
    },
    "settings.resetAllConfirm": {
        en: "Reset every override?",
        ru: "Сбросить все переопределения?",
        uk: "Скинути всі перевизначення?"
    },
    "settings.reset": {
        en: "Reset",
        ru: "Сбросить",
        uk: "Скинути"
    },
    "settings.keep": {
        en: "Keep",
        ru: "Оставить",
        uk: "Залишити"
    },
    "settings.decrease": {
        en: "Decrease",
        ru: "Уменьшить",
        uk: "Зменшити"
    },
    "settings.increase": {
        en: "Increase",
        ru: "Увеличить",
        uk: "Збільшити"
    },
    "access.decreaseValue": {
        en: "Decrease value",
        ru: "Уменьшить значение",
        uk: "Зменшити значення"
    },
    "access.increaseValue": {
        en: "Increase value",
        ru: "Увеличить значение",
        uk: "Збільшити значення"
    },
    "access.resetSetting": {
        en: "Reset this setting",
        ru: "Сбросить этот параметр",
        uk: "Скинути цей параметр"
    },

    // ---- the colour rows and the custom editor ----
    // %1 is the row's own label, %2 a hex value.
    "color.currently": {
        en: "%1 is currently %2",
        ru: "%1 сейчас: %2",
        uk: "%1 зараз: %2"
    },
    "color.openEditor": {
        en: "Open the custom colour editor for %1",
        ru: "Открыть редактор цвета для %1",
        uk: "Відкрити редактор кольору для %1"
    },
    "color.confirmHex": {
        en: "Confirm %1 hex",
        ru: "Применить hex для %1",
        uk: "Застосувати hex для %1"
    },
    "color.invalidHex": {
        en: "invalid hex — use #RGB or #RRGGBB",
        ru: "неверный hex — используйте #RGB или #RRGGBB",
        uk: "хибний hex — використовуйте #RGB або #RRGGBB"
    },
    "color.editor.title": {
        en: "Edit colors",
        ru: "Редактирование цвета",
        uk: "Редагування кольору"
    },
    "color.editor.cancelDraft": {
        en: "Cancel the custom colour draft",
        ru: "Отменить черновик цвета",
        uk: "Скасувати чернетку кольору"
    },
    "color.editor.confirm": {
        en: "Confirm the custom %1 colour",
        ru: "Применить свой цвет для %1",
        uk: "Застосувати власний колір для %1"
    },
    "color.editor.apply": {
        en: "Apply",
        ru: "Применить",
        uk: "Застосувати"
    },
    "color.editor.cancel": {
        en: "Cancel",
        ru: "Отмена",
        uk: "Скасувати"
    },
    "color.editor.cancelEdit": {
        en: "Cancel colour edit",
        ru: "Отменить изменение цвета",
        uk: "Скасувати редагування кольору"
    },
    "color.editor.invalid": {
        en: "invalid",
        ru: "неверно",
        uk: "хибно"
    },
    // The theme's colours offered inside the editor; a click fills the
    // draft, Apply still commits. %1 is a hex value.
    "color.editor.suggestions": {
        en: "Theme",
        ru: "Тема",
        uk: "Тема"
    },
    "color.editor.suggestion": {
        en: "Use %1",
        ru: "Взять %1",
        uk: "Узяти %1"
    },

    // ---- the emoji page ----
    // tests/ui-strings.qml pins the en/ru/uk values verbatim.
    "emoji.searchPlaceholder": {
        en: "Search",
        ru: "Поиск",
        uk: "Пошук"
    },
    "emoji.clickToSearch": {
        en: "Click to search emoji",
        ru: "Нажмите для поиска эмодзи",
        uk: "Натисніть для пошуку емодзі"
    },
    "emoji.access.searchArmed": {
        en: "Search field — typing goes here",
        ru: "Поле поиска — ввод идёт сюда",
        uk: "Поле пошуку — введення йде сюди"
    },
    "emoji.access.searchDisarmed": {
        en: "Search field — click to type here",
        ru: "Поле поиска — нажмите для ввода",
        uk: "Поле пошуку — натисніть для введення"
    },
    "action.close": {
        en: "Close",
        ru: "Закрыть",
        uk: "Закрити"
    },
    "emoji.clearSearch": {
        en: "Clear search",
        ru: "Очистить поиск",
        uk: "Очистити пошук"
    },
    // The free-drag strip's hover help (the strip is the keyboard card's
    // drag grammar wearing a new host).
    "emoji.dragStrip": {
        en: "Drag to move the page",
        ru: "Перетащите, чтобы переместить страницу",
        uk: "Перетягніть, щоб перемістити сторінку"
    },
    "emoji.chooseTone": {
        en: "Choose skin tone",
        ru: "Выбрать тон кожи",
        uk: "Вибрати тон шкіри"
    },
    "emoji.mostFrequent": {
        en: "Most Frequent",
        ru: "Частые",
        uk: "Часті"
    },
    "emoji.recent": {
        en: "Recent",
        ru: "Недавние",
        uk: "Нещодавні"
    },
    // The page's standing disclosure: a pick goes through the clipboard.
    "emoji.clipboardNote": {
        en: "Picking an emoji replaces the clipboard",
        ru: "Выбор эмодзи заменяет содержимое буфера обмена",
        uk: "Вибір емодзі замінює вміст буфера обміну"
    },
    "emoji.wlClipboardMissing": {
        en: "Install wl-clipboard to pick emoji",
        ru: "Установите wl-clipboard, чтобы вставлять эмодзи",
        uk: "Встановіть wl-clipboard, щоб вставляти емодзі"
    },
    "emoji.noMatches": {
        en: "No matches",
        ru: "Ничего не найдено",
        uk: "Нічого не знайдено"
    },
    // %1 is the emoji's own catalogue name (data, always English).
    "access.insert": {
        en: "Insert %1",
        ru: "Вставить %1",
        uk: "Вставити %1"
    },
    // The tone picker's names; EmojiPage.js's table keeps the English
    // label as data and toneNameId maps each value here.
    "emoji.tone.default": {
        en: "Default skin tone",
        ru: "Стандартный тон кожи",
        uk: "Стандартний тон шкіри"
    },
    "emoji.tone.light": {
        en: "Light skin tone",
        ru: "Светлый тон кожи",
        uk: "Світлий тон шкіри"
    },
    "emoji.tone.mediumLight": {
        en: "Medium-light skin tone",
        ru: "Средне-светлый тон кожи",
        uk: "Середньо-світлий тон шкіри"
    },
    "emoji.tone.medium": {
        en: "Medium skin tone",
        ru: "Средний тон кожи",
        uk: "Середній тон шкіри"
    },
    "emoji.tone.mediumDark": {
        en: "Medium-dark skin tone",
        ru: "Средне-тёмный тон кожи",
        uk: "Середньо-темний тон шкіри"
    },
    "emoji.tone.dark": {
        en: "Dark skin tone",
        ru: "Тёмный тон кожи",
        uk: "Темний тон шкіри"
    }
}

function ids() {
    var out = []
    for (var id in STRINGS) {
        if (Object.prototype.hasOwnProperty.call(STRINGS, id)) out.push(id)
    }
    return out
}

// The effective UI language. An explicit shipped language wins; "auto" (and
// anything else — the store rejects junk at the file, this is the
// runtime's own last word) follows the ACTIVE LAYOUT's code: ua speaks
// Ukrainian, ru Russian, every other code English. Lowercased before
// comparing, the placeholder's own rule.
function languageFor(layoutCode, override, layoutCodes) {
    // An override pins the UI only when
    // its language is offered — see languageChoices; anything else is
    // inert (stale file, hand edit, layouts shrank) and the layout
    // answers. Nothing is ever shoved into a seat that cannot type it.
    var choice = String(override || "").toLowerCase()
    // "auto" rides the offered list so the ROW can show it selected —
    // but for resolution it means "no override": the layout answers.
    var offered = languageChoices(layoutCodes)
    if (choice !== "auto" && offered.indexOf(choice) !== -1) return choice
    var code = String(layoutCode || "").toLowerCase()
    if (code === "ua") return "uk"
    if (code === "ru") return "ru"
    return "en"
}

/// The languages the Interface language row may offer: Auto and English always
/// (English is the product's fallback), plus each translation whose
/// layout code the seat carries. `layoutCodes` is the seat's installed
/// xkb list (Keyboard.layoutCodes); junk, case and duplicates cost
/// nothing. The owner's call: a us,ua seat sees Auto/English/
/// Українська — no Русский segment for a language it cannot type;
/// a seat with ru gains it.
function languageChoices(layoutCodes) {
    var codes = Array.isArray(layoutCodes) ? layoutCodes : []
    var lower = []
    for (var i = 0; i < codes.length; i++)
        lower.push(String(codes[i] || "").toLowerCase())
    var out = ["auto", "en"]
    if (lower.indexOf("ru") !== -1) out.push("ru")
    if (lower.indexOf("ua") !== -1) out.push("uk")
    return out
}

// The one lookup. Throws on an unknown id or an empty translation —
// loudly, where a suite can hear it. `args` is optional and fills
// "%1", "%2", … in order (Qt's qsTr idiom).
function tr(id, lang, args) {
    var entry = Object.prototype.hasOwnProperty.call(STRINGS, id)
        ? STRINGS[id] : undefined
    if (!entry)
        throw new Error("UiStrings: unknown id '" + id + "'")
    var choice = LANGUAGES.indexOf(lang) !== -1 ? lang : "en"
    var text = entry[choice]
    if (typeof text !== "string" || text.trim() === "")
        throw new Error("UiStrings: id '" + id + "' has no " + choice)
    if (args) {
        for (var i = 0; i < args.length; i++) {
            text = text.replace("%" + (i + 1), String(args[i]))
        }
    }
    return text
}
