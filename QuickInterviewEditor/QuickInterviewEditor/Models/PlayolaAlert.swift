import Foundation

/// An alert a model asks its window to show: the title and message are all the view renders,
/// and dismissing it clears the model's `presentedAlert`.
struct PlayolaAlert: Equatable, Sendable {
  var title: String
  var message: String
}
