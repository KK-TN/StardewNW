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
}
