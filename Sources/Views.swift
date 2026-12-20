import SwiftUI
import Charts

struct RootView: View {
    var body: some View {
        TabView {
            NavigationStack { DashboardView() }.tabItem { Label("Обзор", systemImage: "square.grid.2x2") }
            NavigationStack { HistoryView() }.tabItem { Label("История", systemImage: "clock") }
            NavigationStack { SettingsView() }.tabItem { Label("Настройки", systemImage: "gearshape") }
        }.tint(.teal)
    }
}

struct DashboardView: View {
    @EnvironmentObject private var store: HealthStore
    @State private var showReport = false
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(Date(), format: .dateTime.day().month(.wide)).font(.subheadline).foregroundStyle(.secondary)
                        Text("Ваш день\nв деталях").font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Image(systemName: "heart.text.clipboard.fill").font(.system(size: 44)).foregroundStyle(.teal)
                        .accessibilityHidden(true)
                }
                SyncStatusView()
                Picker("Период", selection: $store.selectedDays) {
                    Text("24 часа").tag(1); Text("7 дней").tag(7); Text("30 дней").tag(30)
                }.pickerStyle(.segmented)
                Button {
                    Task { await store.createReport(); showReport = store.exportURLs["HealthDay-24h.zip"] != nil }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Проанализировать с помощью ИИ").font(.headline)
                            Text("Обновить данные и подготовить отчёт за 24 часа").font(.caption).opacity(0.9)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.doc")
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).foregroundStyle(.white)
                    .background(LinearGradient(colors: [.teal, Color(red: 0.06, green: 0.38, blue: 0.48)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 24))
                    .disabled(store.busy)
                if store.busy { ProgressView("Обрабатываем запрос…").frame(maxWidth: .infinity).accessibilityLabel("Идёт синхронизация или подготовка отчёта") }
                HStack { Text("Показатели").font(.title2.bold()); Spacer(); Text("\(store.selectedDays == 1 ? "24 часа" : "\(store.selectedDays) дней")").font(.caption).foregroundStyle(.secondary) }
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(MetricCatalog.all) { metric in
                        NavigationLink { MetricDetailView(metric: metric) } label: {
                            MetricCard(metric: metric, summary: summary(metric))
                        }.buttonStyle(.plain)
                    }
                }
                let unknown = Set(store.visibleRows.filter { MetricCatalog.match($0.dataType) == nil }.map(\.dataType)).sorted()
                if !unknown.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Дополнительные данные API").font(.headline)
                        ForEach(unknown, id: \.self) { type in
                            NavigationLink(type) {
                                MetricDetailView(metric: Metric(id: type, title: "Дополнительный показатель", icon: "list.bullet", typeFragments: [type], primaryFields: [], unit: nil))
                            }.font(.caption)
                        }
                    }.padding().healthCard()
                }
                Text("Значения появляются после получения данных Huawei. Пропуски не заменяются нулями. HealthDay не ставит диагнозов.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20)
        }.background(Color(uiColor: .systemGroupedBackground)).navigationTitle("HealthDay").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button { Task { await store.synchronize() } } label: { Image(systemName: "arrow.clockwise") }.disabled(store.busy).accessibilityLabel("Синхронизировать выбранный период") }
            .refreshable { await store.synchronize() }
            .sheet(isPresented: $showReport) { ReportView() }
    }
    private func summary(_ metric: Metric) -> MetricSummary {
        Summarizer.summarize(metric, rows: store.visibleRows, from: store.from, to: Date())
    }
}

struct SyncStatusView: View {
    @EnvironmentObject private var store: HealthStore
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(store.connected ? "Huawei ID подключён" : "Подключите Huawei Health", systemImage: store.connected ? "checkmark.shield" : "link")
                .font(.subheadline.bold()).foregroundStyle(store.connected ? Color.teal : Color.secondary)
            if let date = store.snapshot.attemptAt {
                Text("Последняя попытка: \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                if let success = store.snapshot.completedAt { Text("Запросы завершены: \(success.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary) }
                if !store.snapshot.complete { Label("Синхронизация неполная", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
            } else { Text("Синхронизация ещё не выполнялась").font(.caption).foregroundStyle(.secondary) }
            if !store.connected {
                NavigationLink("Настроить подключение") { SettingsView() }.font(.subheadline)
            }
            if let first = store.snapshot.issues.first { Text(first.message).font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).healthCard()
    }
}

struct MetricCard: View {
    let metric: Metric
    let summary: MetricSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: metric.icon).font(.title3).foregroundStyle(.teal)
            Text(metric.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let value = summary.value {
                    Text(value, format: .number.precision(.fractionLength(0...1))).font(.title2.bold()).minimumScaleFactor(0.7)
                    Text(summary.unit ?? "").font(.caption).foregroundStyle(.secondary)
                } else { Text("—").font(.title2.bold()).foregroundStyle(.secondary) }
            }
            Text(summary.measurementCount == 0 ? "Нет полученных данных" : "Полей и измерений: \(summary.measurementCount)")
                .font(.caption2).foregroundStyle(.secondary)
            if summary.warning != nil { Label("Проверьте источники", systemImage: "info.circle").font(.caption2).foregroundStyle(.orange) }
        }.frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading).padding(16).healthCard()
    }
}

struct MetricDetailView: View {
    @EnvironmentObject private var store: HealthStore
    let metric: Metric
    @State private var field = ""
    @State private var selectedDate: Date?
    private var rows: [HealthMeasurement] { store.visibleRows.filter { $0.metricID == metric.id } }
    // Chart series are keyed by both source and field; units are never mixed in one line.
    private var seriesKeys: [String] { Set(rows.filter { $0.number != nil }.map { $0.source + "|" + $0.dataType + "|" + $0.field }).sorted() }
    private var chartRows: [HealthMeasurement] { rows.filter { $0.number != nil && $0.source + "|" + $0.dataType + "|" + $0.field == field }.sorted { $0.start < $1.start } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("Период", selection: $store.selectedDays) { Text("24 часа").tag(1); Text("7 дней").tag(7); Text("30 дней").tag(30) }.pickerStyle(.segmented)
                let summary = Summarizer.summarize(metric, rows: rows, from: store.from, to: Date())
                MetricCard(metric: metric, summary: summary)
                Text(summary.method).font(.footnote).foregroundStyle(.secondary)
                if let warning = summary.warning { Text(warning).font(.footnote).foregroundStyle(.orange) }
                if metric.id == "sleep" { SleepPhaseView(rows: rows) }
                if !seriesKeys.isEmpty {
                    Picker("Поле и источник графика", selection: $field) {
                        ForEach(seriesKeys, id: \.self) { key in Text(seriesTitle(key)).tag(key) }
                    }.pickerStyle(.menu)
                    Chart(chartRows) { row in
                        PointMark(x: .value("Время", row.start), y: .value(row.field, row.number ?? .nan))
                            .foregroundStyle(.teal)
                        if let selectedDate {
                            RuleMark(x: .value("Выбранное время", selectedDate)).foregroundStyle(.secondary.opacity(0.4))
                        }
                    }.frame(height: 220).chartXSelection(value: $selectedDate)
                        .accessibilityLabel("График измерений. Значения также доступны в истории ниже")
                    Text("\(chartRows.first?.unit ?? "Единица не указана в подтверждённой схеме"). Каждая точка — полученное измерение; пропуски не соединяются.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let selectedDate, let nearest = chartRows.min(by: { abs($0.start.timeIntervalSince(selectedDate)) < abs($1.start.timeIntervalSince(selectedDate)) }) {
                        Text("\(nearest.start.formatted(date: .abbreviated, time: .shortened)): \(nearest.value.text ?? "—") \(nearest.unit ?? "")")
                            .font(.subheadline.monospacedDigit())
                    }
                }
                Text("История измерений").font(.title3.bold())
                if rows.isEmpty {
                    ContentUnavailableView("Данные не получены", systemImage: metric.icon,
                        description: Text("Проверьте разрешения Huawei и выполните синхронизацию выбранного периода. Доступность зависит от API и устройства."))
                }
                LazyVStack(spacing: 10) {
                    ForEach(rows.sorted { $0.start > $1.start }) { row in MeasurementRow(row: row) }
                }
            }.padding(20)
        }.background(Color(uiColor: .systemGroupedBackground)).navigationTitle(metric.title).navigationBarTitleDisplayMode(.inline)
            .onAppear { if !seriesKeys.contains(field) { field = seriesKeys.first ?? "" } }
            .onChange(of: seriesKeys) { _, keys in if !keys.contains(field) { field = keys.first ?? "" } }
            .toolbar { Button { Task { await store.synchronize() } } label: { Image(systemName: "arrow.clockwise") }.disabled(store.busy) }
    }
    private func seriesTitle(_ key: String) -> String {
        guard let row = rows.first(where: { $0.source + "|" + $0.dataType + "|" + $0.field == key }) else { return key }
        return "\(row.field) · \(row.sourceName) · \(row.source.suffix(8))"
    }
}

struct MeasurementRow: View {
    let row: HealthMeasurement
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text(row.value.pretty).font(.caption.monospaced()).textSelection(.enabled)
                Text("Тип: \(row.dataType)\nИсточник: \(row.source)\nВид: \(row.kind)\nНачало: \(row.rawStart)\nКонец: \(row.rawEnd)\nЧасовой пояс источника: \(row.timeZone ?? "не указан")\nЕдиница: \(row.unit ?? "не подтверждена; см. исходный ответ")")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(row.field == "record" ? "Запись" : row.field).font(.subheadline.weight(.medium))
                    Spacer()
                    if let text = row.value.text { Text(text + " " + (row.unit ?? "")).font(.subheadline.monospacedDigit()).lineLimit(1) }
                }
                Text(row.start.formatted(date: .abbreviated, time: .shortened) + " · " + row.sourceName).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14).healthCard()
    }
}

struct HistoryView: View {
    @EnvironmentObject private var store: HealthStore
    @State private var search = ""
    var body: some View {
        List {
            Section {
                Picker("Период", selection: $store.selectedDays) { Text("24 часа").tag(1); Text("7 дней").tag(7); Text("30 дней").tag(30) }.pickerStyle(.segmented)
                Text("Загружено полей: \(store.visibleRows.count). Время отображается в часовом поясе iPhone.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Измерения и записи") {
                ForEach(store.visibleRows.filter { search.isEmpty || ($0.dataType + $0.field + $0.sourceName).localizedCaseInsensitiveContains(search) }.sorted { $0.start > $1.start }) { row in
                    MeasurementRow(row: row).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if store.visibleRows.isEmpty { Text("История пуста. Подключите Huawei ID и загрузите данные.").foregroundStyle(.secondary) }
            }
        }.navigationTitle("История").searchable(text: $search, prompt: "Показатель или источник")
            .refreshable { await store.synchronize() }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: HealthStore
    @State private var pairing = ""
    @State private var erase = false
    var body: some View {
        Form {
            Section("Huawei Health") {
                Label(store.connected ? "Huawei ID подключён" : "Не подключено", systemImage: "person.crop.circle")
                Text("Вход проходит только на сайте Huawei. Пароль Huawei в HealthDay не вводится.").font(.footnote).foregroundStyle(.secondary)
                TextField("HTTPS-адрес вашего OAuth-сервера", text: $store.config.brokerURL)
                    .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(store.connected || store.busy)
                SecureField("Ключ подключения сервера", text: $pairing).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(store.connected || store.busy)
                Toggle("Разрешаю передачу OAuth-токенов указанному серверу", isOn: $store.config.brokerConsent).disabled(store.connected || store.busy)
                Text("Сервер необходим для хранения секрета приложения Huawei. Он получает код входа и токены. Медицинские данные приложение запрашивает напрямую у Huawei. Используйте только свой проверенный сервер.").font(.footnote).foregroundStyle(.secondary)
                Button("Сохранить настройки") { store.saveConfig(pairing: pairing); pairing = "" }.disabled(store.busy || store.connected)
                Button(store.connected ? "Подключить Huawei ID повторно" : "Подключить Huawei ID") {
                    store.saveConfig(pairing: pairing); pairing = ""; Task { await store.connect() }
                }.disabled(store.busy || !store.config.brokerConsent || store.config.url == nil)
                if store.connected { Button("Отключить на этом iPhone", role: .destructive) { Task { await store.disconnect() } }.disabled(store.busy) }
                Text("Отключение удаляет токены с iPhone. Для отзыва разрешений у Huawei используйте управление авторизованными приложениями в Huawei ID / Huawei Health.").font(.caption).foregroundStyle(.secondary)
                Text("При новом входе начнётся отдельная история. Предыдущая сохранится локальным архивом и удалится при выборе «Удалить все локальные данные».").font(.caption).foregroundStyle(.secondary)
            }
            Section("Обновление данных") {
                Toggle("Обновлять при открытии приложения", isOn: $store.config.autoSync)
                Text("Не чаще одного раза в 15 минут. iOS не гарантирует постоянную фоновую синхронизацию.").font(.caption).foregroundStyle(.secondary)
                Button("Синхронизировать выбранный период") { Task { await store.synchronize() } }.disabled(store.busy)
                SyncStatusView()
            }
            Section("Оформление") {
                Picker("Тема", selection: $store.config.theme) {
                    Text("Как в системе").tag("system"); Text("Светлая").tag("light"); Text("Тёмная").tag("dark")
                }
                Text("На iOS 26 и новее карточки используют Liquid Glass; на предыдущих версиях — системные материалы.").font(.caption).foregroundStyle(.secondary)
            }
            if !store.config.scopes.isEmpty {
                Section("Запрошенные разрешения") { ForEach(store.config.scopes, id: \.self) { Text($0.replacingOccurrences(of: "https://www.huawei.com/healthkit/", with: "")).font(.caption) } }
            }
            if !store.snapshot.issues.isEmpty {
                Section("Ошибки последней синхронизации") { ForEach(store.snapshot.issues) { issue in VStack(alignment: .leading) { Text(issue.category).font(.caption.bold()); Text(issue.message).font(.caption) } } }
            }
            Section("Приватность и установка") {
                Text("Данные хранятся на iPhone с защитой файлов и исключены из резервного копирования. Токены — в Keychain. Отчёт передаётся только после выбора получателя вами.").font(.footnote)
                Text("При бесплатной подписи обновляйте HealthDay и AltStore до истечения 7 дней. Проверьте дату в AltStore → My Apps и используйте Refresh All при доступном AltServer.").font(.footnote)
                Button("Удалить подготовленные отчёты") { do { try store.clearReports() } catch { store.error = error.localizedDescription } }.disabled(store.busy)
                Button("Удалить все локальные данные", role: .destructive) { erase = true }.disabled(store.busy)
            }
        }.navigationTitle("Настройки")
            .onChange(of: store.config.autoSync) { _, _ in store.saveConfig() }
            .onChange(of: store.config.theme) { _, _ in store.saveConfig() }
            .confirmationDialog("Удалить историю, отчёты и токены с этого iPhone?", isPresented: $erase, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { Task { await store.eraseAll() } }
            }
    }
}

struct ReportView: View {
    @EnvironmentObject private var store: HealthStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Отчёт за последние 24 часа", systemImage: "doc.zipper").font(.headline)
                    Text("Отчёт подготовлен локально. Он может содержать чувствительные сведения о здоровье. Выберите получателя самостоятельно.").font(.footnote)
                    Text("Сначала проверьте report.md и summary.json: при ошибке синхронизации отчёт содержит предупреждение, а отсутствующие данные остаются пустыми.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Архив") {
                    if let zip = store.exportURLs["HealthDay-24h.zip"] { ShareLink(item: zip) { Label("Поделиться ZIP или сохранить в «Файлы»", systemImage: "square.and.arrow.up") } }
                }
                Section("Отдельные файлы") {
                    ForEach(["summary.json", "measurements.csv", "raw_data.json", "report.md", "instructions.txt"], id: \.self) { name in
                        if let url = store.exportURLs[name] { ShareLink(item: url) { Label(name, systemImage: "doc") } }
                    }
                }
                Section("Анализ в ChatGPT") {
                    Text("Если ChatGPT доступен в меню «Поделиться», выберите его. Иначе сохраните файлы и прикрепите их в своём чате ChatGPT. Если ZIP не открывается, передайте JSON и CSV отдельно, затем текст instructions.txt. Платный API не используется.").font(.footnote)
                }
            }.navigationTitle("Отчёт готов").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Готово") { dismiss() } }
        }.presentationDetents([.large])
    }
}

private extension View {
    @ViewBuilder func healthCard() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
    }
}

private struct SleepPhaseView: View {
    let rows: [HealthMeasurement]
    @State private var source = ""
    @State private var selectedDate: Date?
    private var phases: [HealthMeasurement] { rows.filter { $0.dataType == "com.huawei.continuous.sleep.fragment" && $0.field == "sleep_state" && $0.number != nil } }
    private var sources: [String] { Set(phases.map(\.source)).sorted() }
    private var selected: [HealthMeasurement] { phases.filter { $0.source == source } }
    private func title(_ row: HealthMeasurement) -> String {
        switch row.number {
        case 1: return "Лёгкий"
        case 2: return "REM"
        case 3: return "Глубокий"
        case 4: return "Бодрствование"
        case 5: return "Дневной сон"
        default: return "Неизвестная фаза"
        }
    }
    var body: some View {
        if !phases.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Фазы сна").font(.headline)
                Picker("Источник фаз сна", selection: $source) {
                    ForEach(sources, id: \.self) { s in Text(phases.first(where: { $0.source == s })?.sourceName ?? s).tag(s) }
                }
                Chart(selected) { row in
                    BarMark(xStart: .value("Начало", row.start), xEnd: .value("Конец", row.end), y: .value("Фаза", title(row)))
                        .foregroundStyle(by: .value("Фаза", title(row)))
                    if let selectedDate { RuleMark(x: .value("Время", selectedDate)).foregroundStyle(.secondary) }
                }.frame(height: 190).chartXSelection(value: $selectedDate)
                if let selectedDate, let row = selected.first(where: { $0.start <= selectedDate && $0.end >= selectedDate }) {
                    Text("\(title(row)): \(row.start.formatted(date: .omitted, time: .shortened))–\(row.end.formatted(date: .omitted, time: .shortened))").font(.caption)
                }
            }.onAppear { source = sources.first ?? "" }
                .onChange(of: sources) { _, s in if !s.contains(source) { source = s.first ?? "" } }
        }
    }
}
