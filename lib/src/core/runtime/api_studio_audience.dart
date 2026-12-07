/// Who opens API Studio's screens in this build. Set it with
/// `ApiStudio.initialize(audience: ...)`.
enum ApiStudioAudience {
  /// Developers and QA: every tool, including Edit & Run, cURL, deleting
  /// logs, add-on tabs and the cloud dashboard link.
  developer,

  /// Your app's end users, e.g. behind a "Report a problem" entry in your
  /// Settings screen.
  ///
  /// Logs are read-only and the main action is **Send report**. Edit & Run,
  /// cURL, deleting logs, the File Explorer and the cloud dashboard link are
  /// hidden, and `ApiStudioFeature.fileExplorer` is ignored.
  endUser,
}
