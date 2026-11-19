import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var watchSync = PhoneWatchSync.shared

    @State private var baseURL = DeyeCredentials.defaultBaseURL
    @State private var appId = ""
    @State private var appSecret = ""
    @State private var loginKind: LoginKind = .email
    @State private var login = ""
    @State private var countryCode = ""
    @State private var password = ""
    @State private var hasStoredPassword = false
    @State private var stationIdText = ""
    @State private var invertSign = false
    @State private var demoMode = false
    @State private var capacityText = ""
    @State private var reserveText = "20"
    @State private var errorText: String?
    @State private var showDebug = false

    var body: some View {
        Form {
            Section {
                TextField("Base URL", text: $baseURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Облако Deye")
            } footer: {
                Text(baseURLFooter)
            }

            Section {
                TextField("AppID", text: $appId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("AppSecret", text: $appSecret)
            } header: {
                Text("Ключи приложения")
            } footer: {
                Text("Создаются бесплатно на developer.deyecloud.com.")
            }

            Section {
                Picker("Вход по", selection: $loginKind) {
                    ForEach(LoginKind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                if loginKind == .mobile {
                    TextField("Код страны (например, 380)", text: $countryCode)
                        .keyboardType(.numberPad)
                }
                TextField(loginKind.title, text: $login)
                    .keyboardType(loginKind == .email ? .emailAddress : .default)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(hasStoredPassword ? "Пароль сохранён — введите новый, чтобы заменить" : "Пароль", text: $password)
            } header: {
                Text("Аккаунт Deye Cloud")
            } footer: {
                Text("Пароль хранится только как SHA-256-хэш в Keychain телефона (так требует API) и уходит только на сервер Deye из поля Base URL.")
            }

            Section {
                TextField("ID станции (если станций несколько)", text: $stationIdText)
                    .keyboardType(.numberPad)
                Toggle("Развернуть заряд и разряд", isOn: $invertSign)
                Toggle("Демо-данные (без облака)", isOn: $demoMode)
            } header: {
                Text("Данные")
            } footer: {
                Text("Если пусто, станция выбирается автоматически. Разворот включайте, когда разряд показывается как заряд. Демо-режим нужен, чтобы посмотреть виджет без ключей.")
            }

            Section {
                TextField("Ёмкость батареи, кВт·ч (например, 4,8)", text: $capacityText)
                    .keyboardType(.decimalPad)
                TextField("Минимальный заряд, %", text: $reserveText)
                    .keyboardType(.numberPad)
            } header: {
                Text("Оценка «на сколько хватит»")
            } footer: {
                Text("Считается при разряде: (заряд − минимальный) × ёмкость ÷ текущая мощность. Минимальный заряд — тот, ниже которого инвертор не разряжает батарею (по умолчанию 20%). Это оценка по текущей нагрузке, она меняется вместе с ней.")
            }

            Section {
                LabeledContent("Apple Watch", value: watchSync.status.text)
            } header: {
                Text("Часы")
            } footer: {
                Text("Ключи и токен отправляются на часы автоматически: виджет на циферблате сам ходит в облако Deye, без iPhone рядом.")
            }

            Section {
                Button("Сохранить и проверить") { saveAndCheck() }
                if let errorText {
                    Text(errorText).font(.footnote).foregroundStyle(.red)
                }
            }

            Section {
                Button("Удалить сохранённые ключи и токен", role: .destructive) { wipe() }
            }
        }
        .navigationTitle("Настройки")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showDebug) { DebugView() }
        .onAppear(perform: load)
        .onDisappear { Task { await model.refresh() } }
        .onChange(of: capacityText) { _, text in
            model.shared.batteryCapacityKWh = parseNumber(text)
        }
        .onChange(of: reserveText) { _, text in
            if let value = parseNumber(text) { model.shared.reservePercent = min(90, max(0, value)) }
        }
        .onChange(of: invertSign) { _, newValue in
            guard model.shared.invertBatterySign != newValue else { return }
            model.shared.invertBatterySign = newValue
            Task { await model.refresh() }
        }
        .onChange(of: demoMode) { _, newValue in
            guard model.shared.demoMode != newValue else { return }
            model.shared.demoMode = newValue
            Task { await model.refresh() }
        }
    }

    // MARK: - Логика

    private var baseURLFooter: String {
        guard let normalized = BaseURL.normalize(baseURL) else {
            return "Нужен адрес вида https://eu1-developer.deyecloud.com/v1.0"
        }
        if !BaseURL.isOfficialHost(normalized) {
            return "Внимание: это не адрес deyecloud.com. Ключи и хэш пароля будут отправлены на него."
        }
        return "Если аккаунт в другом дата-центре, укажите адрес из документации developer.deyecloud.com."
    }

    private func parseNumber(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    private func load() {
        if let credentials = model.secrets.loadCredentials() {
            baseURL = credentials.baseURL
            appId = credentials.appId
            appSecret = credentials.appSecret
            loginKind = credentials.loginKind
            login = credentials.login
            countryCode = credentials.countryCode
            hasStoredPassword = true
        }
        stationIdText = model.shared.stationId.map { String($0) } ?? ""
        invertSign = model.shared.invertBatterySign
        demoMode = model.shared.demoMode
        capacityText = model.shared.batteryCapacityKWh.map { String($0) } ?? ""
        reserveText = String(Int(model.shared.reservePercent))
    }

    private func saveAndCheck() {
        errorText = nil
        guard let normalizedURL = BaseURL.normalize(baseURL) else {
            errorText = "Base URL должен начинаться с https://"
            return
        }
        let existing = model.secrets.loadCredentials()
        // Пароль не обрезаем: пробелы могут быть его частью.
        let passwordHash: String? = password.isEmpty ? existing?.passwordSHA256 : password.sha256Hex
        let trimmedAppId = appId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLogin = login.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCountry = countryCode.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let passwordHash, !trimmedAppId.isEmpty, !trimmedSecret.isEmpty, !trimmedLogin.isEmpty else {
            errorText = "Заполните AppID, AppSecret, логин и пароль."
            return
        }
        if loginKind == .mobile && trimmedCountry.isEmpty {
            errorText = "Для входа по телефону нужен код страны."
            return
        }

        let credentials = DeyeCredentials(
            baseURL: normalizedURL,
            appId: trimmedAppId,
            appSecret: trimmedSecret,
            loginKind: loginKind,
            login: trimmedLogin,
            countryCode: trimmedCountry,
            passwordSHA256: passwordHash
        )
        do {
            try model.secrets.saveCredentials(credentials)
        } catch {
            errorText = DeyeCloudClient.message(for: error)
            return
        }
        if credentials != existing {
            model.secrets.deleteToken()
            model.shared.clearAuthFailure()
        }
        applyStation()
        // Ключи заданы — демо-режим больше не нужен.
        if demoMode {
            demoMode = false
            model.shared.demoMode = false
        }
        password = ""
        hasStoredPassword = true
        watchSync.syncIfNeeded()
        showDebug = true
    }

    private func applyStation() {
        let text = stationIdText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            model.shared.stationId = nil
            model.shared.stationName = nil
        } else if let id = Int64(text), id != model.shared.stationId {
            model.shared.stationId = id
            model.shared.stationName = nil
            model.shared.inverterSN = nil
        }
    }

    private func wipe() {
        model.secrets.deleteCredentials()
        model.secrets.deleteToken()
        model.shared.clearAuthFailure()
        model.shared.stationId = nil
        model.shared.stationName = nil
        model.shared.inverterSN = nil
        model.shared.lastSnapshot = nil
        model.shared.lastErrorMessage = nil
        baseURL = DeyeCredentials.defaultBaseURL
        appId = ""
        appSecret = ""
        login = ""
        countryCode = ""
        password = ""
        stationIdText = ""
        hasStoredPassword = false
        watchSync.syncIfNeeded()
        Task { await model.refresh() }
    }
}
