using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using UnityEditor;
using UnityEditor.Build.Reporting;
using UnityEngine;

/// <summary>Batch-only builds from an isolated release checkout. Never launches a player.</summary>
public static class TablefrontPreviewBuild
{
    const string ScenePath = "Assets/Scenes/Tablefront.unity";
    const string PolicyPath = "Assets/Resources/commander-policy.json";
    const string AudioPath = "ProjectSettings/AudioManager.asset";
    const string QaCompany = "TablefrontReleaseQA";

    [Serializable]
    sealed class PlayerReport
    {
        public int schema = 1;
        public string candidateId, kind, result, builtAtUtc, unityVersion, scene;
        public string playerRoot, executablePath, company, product, bundleVersion;
        public int errors, warnings;
        public long bytes;
        public double durationSeconds;
        public bool audioDisabled;
    }

    [Serializable]
    sealed class ResourceHash
    {
        public string relativePath, sha256;
    }

    [Serializable]
    sealed class BuildManifest
    {
        public int schema = 1;
        public string candidateId, builtAtUtc;
        public string productionPlayerRoot, productionBuildReport, qaPlayerRoot, qaBuildReport;
        public string qaCompany, qaProduct, runtimeAssemblySHA256, policySourceSHA256;
        public ResourceHash[] resourceFiles;
        public bool buildOnly, runtimeEquivalent, settingsRestored;
    }

    public static void Build()
    {
        if (!Application.isBatchMode || EditorApplication.isPlayingOrWillChangePlaymode)
            throw new InvalidOperationException("Preview builds require a separate, stopped batch Editor.");
        if (EditorUserBuildSettings.activeBuildTarget != BuildTarget.StandaloneWindows64)
            throw new InvalidOperationException("Start the batch Editor with -buildTarget Win64.");

        string output = Path.GetFullPath(Argument("-tablefront-preview-output"));
        string candidate = Argument("-tablefront-preview-candidate");
        bool buildOnly = OptionalArgument("-tablefrontBuildOnly") != "false";
        string qaProduct = OptionalArgument("-tablefront-preview-qa-product");
        string packageVersion = OptionalArgument("-tablefront-preview-version");
        if (!Regex.IsMatch(candidate, @"\A[A-Za-z0-9][A-Za-z0-9._-]{0,79}\z") ||
            (!buildOnly && (qaProduct == null || !Regex.IsMatch(qaProduct, @"\ACandidate-[a-f0-9]{16}-[a-f0-9]{12}\z"))))
            throw new InvalidOperationException("Invalid candidate or isolated QA identity.");
        if (packageVersion != null && !Regex.IsMatch(packageVersion, @"\A\d+\.\d+\.\d+(\.\d+)?\z"))
            throw new InvalidOperationException("The package version must have three or four numeric parts.");
        string project = Path.GetFullPath(Path.Combine(Application.dataPath, "..")).TrimEnd(Path.DirectorySeparatorChar);
        if (output.Equals(project, StringComparison.OrdinalIgnoreCase) ||
            output.StartsWith(project + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Build output must be outside the isolated Unity project.");
        if (!File.Exists(ScenePath) || !File.Exists(PolicyPath))
            throw new FileNotFoundException("The production scene or frozen Resources policy is missing.");

        string productionRoot = Path.Combine(output, "production");
        string qaRoot = Path.Combine(output, "qa");
        string reports = Path.Combine(output, "reports");
        if (Directory.Exists(productionRoot) || Directory.Exists(qaRoot))
            throw new InvalidOperationException("Use fresh production and QA output directories.");
        Directory.CreateDirectory(reports);
        string productionReport = Path.Combine(reports, "production-build.json");
        string qaReport = Path.Combine(reports, "qa-build.json");
        string company = PlayerSettings.companyName;
        string product = PlayerSettings.productName;
        string version = PlayerSettings.bundleVersion;
        bool audioDisabled = GetAudioDisabled();
        string policyHash = Hash(PolicyPath);
        bool restored = false;

        try
        {
            if (packageVersion != null) PlayerSettings.bundleVersion = packageVersion;
            AssetDatabase.SaveAssets();
            BuildOne(candidate, "production", productionRoot, productionReport);
            if (!buildOnly)
            {
                PlayerSettings.companyName = QaCompany;
                PlayerSettings.productName = qaProduct;
                SetAudioDisabled(true);
                AssetDatabase.SaveAssets();
                BuildOne(candidate, "qa", qaRoot, qaReport);
            }
        }
        finally
        {
            // The outer PowerShell wrapper additionally restores the exact original settings bytes.
            PlayerSettings.companyName = company;
            PlayerSettings.productName = product;
            PlayerSettings.bundleVersion = version;
            SetAudioDisabled(audioDisabled);
            AssetDatabase.SaveAssets();
            restored = PlayerSettings.companyName == company && PlayerSettings.productName == product &&
                PlayerSettings.bundleVersion == version && GetAudioDisabled() == audioDisabled;
            if (!restored) throw new InvalidOperationException("The isolated project's settings were not restored.");
        }

        string assembly = Path.Combine("Tablefront_Data", "Managed", "Assembly-CSharp.dll");
        string runtimeHash = Hash(Path.Combine(productionRoot, assembly));
        ResourceHash[] resources = ResourcesHashes(productionRoot);
        if (!buildOnly)
        {
            if (runtimeHash != Hash(Path.Combine(qaRoot, assembly)))
                throw new InvalidOperationException("Production and QA runtime assemblies differ.");
            ResourceHash[] qaResources = ResourcesHashes(qaRoot);
            if (resources.Length != qaResources.Length || resources.Where((item, index) =>
                    item.relativePath != qaResources[index].relativePath || item.sha256 != qaResources[index].sha256).Any())
                throw new InvalidOperationException("Production and QA packed Resources differ.");
        }
        if (policyHash != Hash(PolicyPath))
            throw new InvalidOperationException("The frozen Resources policy changed during the builds.");

        WriteJson(Path.Combine(reports, "build-manifest.json"), new BuildManifest
        {
            candidateId = candidate, builtAtUtc = DateTime.UtcNow.ToString("o"),
            productionPlayerRoot = productionRoot, productionBuildReport = productionReport,
            qaPlayerRoot = buildOnly ? null : qaRoot, qaBuildReport = buildOnly ? null : qaReport,
            qaCompany = buildOnly ? null : QaCompany, qaProduct = buildOnly ? null : qaProduct,
            runtimeAssemblySHA256 = runtimeHash, policySourceSHA256 = policyHash,
            resourceFiles = resources, buildOnly = buildOnly, runtimeEquivalent = !buildOnly, settingsRestored = restored
        });
        Debug.Log(buildOnly ? "Tablefront production build succeeded; gameplay has not been verified." :
            "Tablefront production and isolated silent QA builds passed their byte-equivalence checks.");
    }

    static void BuildOne(string candidate, string kind, string root, string reportPath)
    {
        Directory.CreateDirectory(root);
        string executable = Path.Combine(root, "Tablefront.exe");
        var options = new BuildPlayerOptions
        {
            scenes = new[] { ScenePath }, locationPathName = executable,
            target = BuildTarget.StandaloneWindows64, options = BuildOptions.None
        };
        BuildReport report = BuildPipeline.BuildPlayer(options);
        if (report == null) throw new InvalidOperationException("Unity produced no build report for " + kind + ".");
        BuildSummary summary = report.summary;
        WriteJson(reportPath, new PlayerReport
        {
            candidateId = candidate, kind = kind, result = summary.result.ToString(),
            builtAtUtc = DateTime.UtcNow.ToString("o"), unityVersion = Application.unityVersion,
            scene = ScenePath, playerRoot = root, executablePath = executable,
            company = PlayerSettings.companyName, product = PlayerSettings.productName,
            bundleVersion = PlayerSettings.bundleVersion, audioDisabled = GetAudioDisabled(),
            errors = summary.totalErrors, warnings = summary.totalWarnings,
            bytes = checked((long)summary.totalSize), durationSeconds = summary.totalTime.TotalSeconds
        });
        if (summary.result != BuildResult.Succeeded || summary.totalErrors != 0 || !File.Exists(executable))
            throw new InvalidOperationException("The " + kind + " player build failed or reported errors.");
    }

    static SerializedObject AudioSettings()
    {
        UnityEngine.Object settings = AssetDatabase.LoadAllAssetsAtPath(AudioPath).FirstOrDefault();
        if (!settings) throw new InvalidOperationException("AudioManager settings could not be loaded.");
        return new SerializedObject(settings);
    }

    static bool GetAudioDisabled()
    {
        using (SerializedObject settings = AudioSettings())
        {
            SerializedProperty property = settings.FindProperty("m_DisableAudio");
            if (property == null || property.propertyType != SerializedPropertyType.Boolean)
                throw new InvalidOperationException("AudioManager's m_DisableAudio setting is unavailable.");
            return property.boolValue;
        }
    }

    static void SetAudioDisabled(bool disabled)
    {
        using (SerializedObject settings = AudioSettings())
        {
            SerializedProperty property = settings.FindProperty("m_DisableAudio");
            if (property == null || property.propertyType != SerializedPropertyType.Boolean)
                throw new InvalidOperationException("AudioManager's m_DisableAudio setting is unavailable.");
            property.boolValue = disabled;
            settings.ApplyModifiedPropertiesWithoutUndo();
        }
        if (GetAudioDisabled() != disabled)
            throw new InvalidOperationException("AudioManager did not accept the requested audio state.");
    }

    static ResourceHash[] ResourcesHashes(string root)
    {
        string data = Path.Combine(root, "Tablefront_Data");
        string[] files = Directory.GetFiles(data, "resources.assets*", SearchOption.TopDirectoryOnly);
        if (!files.Any(path => Path.GetFileName(path) == "resources.assets"))
            throw new FileNotFoundException("The built player's packed Resources are missing.");
        return files.OrderBy(path => Path.GetFileName(path), StringComparer.Ordinal).Select(path =>
            new ResourceHash { relativePath = "Tablefront_Data/" + Path.GetFileName(path), sha256 = Hash(path) }).ToArray();
    }

    static string Hash(string path)
    {
        using (SHA256 sha = SHA256.Create())
        using (FileStream stream = File.OpenRead(path))
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
    }

    static string Argument(string name)
    {
        string value = OptionalArgument(name);
        if (value == null) throw new ArgumentException("Missing batch build argument " + name + ".");
        return value;
    }

    static string OptionalArgument(string name)
    {
        string[] args = Environment.GetCommandLineArgs();
        int index = Array.IndexOf(args, name);
        if (index < 0) return null;
        if (index + 1 >= args.Length || string.IsNullOrWhiteSpace(args[index + 1]))
            throw new ArgumentException("Missing value for batch build argument " + name + ".");
        return args[index + 1];
    }

    static void WriteJson(string path, object record)
    {
        File.WriteAllText(path, JsonUtility.ToJson(record, true), new UTF8Encoding(false));
    }
}
