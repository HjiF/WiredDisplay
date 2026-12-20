/// A setting only an administrator can turn on: a file in a root-owned folder (B05b-08).
public enum RootFlagFile {
    /// True when the file and its folder are owned by root and nobody else can write them.
    public static func isTrusted(fileOwner: UInt32, fileMode: UInt16, fileIsRegular: Bool,
                                 folderOwner: UInt32, folderMode: UInt16) -> Bool {
        let groupOrOtherWrite: UInt16 = 0o022
        return fileIsRegular && fileOwner == 0 && fileMode & groupOrOtherWrite == 0
            && folderOwner == 0 && folderMode & groupOrOtherWrite == 0
    }
}
