package com.stardewnw.stardew_nw;

interface ISmapiFileService {
    void destroy() = 16777114;
    String listModsJson(String modsDirPath) = 1;
    boolean toggleMod(String modsDirPath, String folderName) = 2;
    boolean deleteMod(String modsDirPath, String folderName) = 3;
    int clearAllMods(String modsDirPath) = 4;
    int extractZipToMods(String modsDirPath, String zipPath) = 5;
    String findPatchMatchesJson(String modsDirPath, String fileNamesJson) = 6;
    int applyPatchZipToMod(String modsDirPath, String zipPath, String targetModFolder, String mappingsJson) = 7;
    int installFromStagingDir(String modsDirPath, String stagingDirPath, String fallbackFolderName) = 8;
    int applyPatchFromStagingDir(String modsDirPath, String stagingDirPath, String targetModFolder, String mappingsJson) = 9;
    String readModTextFile(String modsDirPath, String folderName, String relPath) = 10;
    boolean writeModTextFile(String modsDirPath, String folderName, String relPath, String content, boolean backupIfAbsent) = 11;
    boolean restoreOrDeleteModFile(String modsDirPath, String folderName, String relPath, boolean restoreFromBackup) = 12;
    String readSmapiErrorLog(String modsDirPath) = 13;
}
