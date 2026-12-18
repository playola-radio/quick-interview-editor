import SwiftUI

struct PlayolaSettingsView: View {
  let model: PlayolaSettingsModel

  var body: some View {
    Form {
      Section {
        LabeledContent(model.accountRowLabel) {
          VStack(alignment: .trailing, spacing: 2) {
            Text(model.accountValue)
            if let detail = model.accountDetail {
              Text(detail)
                .font(.callout)
                .foregroundStyle(model.accountDetailIsError ? Color.red : Color.secondary)
            }
          }
        }
        if model.showsAccountButton {
          if model.accountButtonIsProminent {
            Button(model.accountButtonTitle) { Task { await model.accountButtonTapped() } }
              .buttonStyle(.borderedProminent)
          } else {
            Button(model.accountButtonTitle) { Task { await model.accountButtonTapped() } }
          }
        }
      } header: {
        Text(model.accountHeader)
      }
      Section {
        LabeledContent(model.autoDownloadLabel) {
          VStack(alignment: .leading, spacing: 4) {
            Toggle(
              model.autoDownloadToggleTitle,
              isOn: Binding(
                get: { model.isAutoDownloadOn },
                set: { model.autoDownloadToggled($0) })
            )
            .toggleStyle(.checkbox)
            Text(model.autoDownloadHelp)
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      } header: {
        Text(model.sourcetapesHeader)
      }
      if model.showsServerPicker {
        Section {
          Picker(
            model.serverLabel,
            selection: Binding(
              get: { model.selectedEnvironment },
              set: { environment in Task { await model.environmentPicked(environment) } })
          ) {
            ForEach(model.environments, id: \.self) { environment in
              Text(environment.label).tag(environment)
            }
          }
          Text(model.serverHelp)
            .font(.callout)
            .foregroundStyle(.secondary)
        } header: {
          Text(model.serverHeader)
        }
      }
    }
    .padding()
    .frame(width: SettingsLayout.tabWidth)
  }
}
