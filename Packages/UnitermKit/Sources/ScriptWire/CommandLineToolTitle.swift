/// The name of the app menu item that installs the `uniterm` command. The app's menu and the
/// command's own refusal text both name it, and the command cannot import the window module, so the
/// title lives in the module they share.
public enum CommandLineToolTitle {
  public static let install = "Install Command Line Tool"
}
