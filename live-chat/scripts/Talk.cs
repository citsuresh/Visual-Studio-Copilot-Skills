// Speaks text with the Windows default voice and writes the word being spoken to a progress file, so the live pill can highlight it.
// Compiled in memory by Add-Type -ReferencedAssemblies System.Speech (Windows PowerShell 5.1 = C# 5): keep the syntax conservative.
using System;
using System.IO;
using System.Speech.Synthesis;
using System.Text;

public static class Talk
{
    public static void Say(string text, string progressPath)
    {
        using (SpeechSynthesizer synthesizer = new SpeechSynthesizer())
        {
            SelectChosenVoice(synthesizer, progressPath);
            synthesizer.SetOutputToDefaultAudioDevice();
            synthesizer.Rate = ReadRate(progressPath);
            synthesizer.SpeakProgress += delegate(object sender, SpeakProgressEventArgs e)
            {
                Write(progressPath, text, e.CharacterPosition, e.CharacterCount, false);
            };
            Write(progressPath, text, 0, 0, false);
            synthesizer.Speak(text);
            Write(progressPath, text, text.Length, 0, true);
        }
    }

    // voice-name.txt (written by the pill's settings, next to the progress file) names an installed voice; missing, empty or unavailable means the Windows default voice.
    private static void SelectChosenVoice(SpeechSynthesizer synthesizer, string progressPath)
    {
        try
        {
            string file = Path.Combine(Path.GetDirectoryName(progressPath), "voice-name.txt");
            if (!File.Exists(file)) { return; }
            string name = File.ReadAllText(file).Trim();
            if (name.Length > 0) { synthesizer.SelectVoice(name); }
        }
        catch (Exception) { }
    }

    // speech-rate.txt (written by the pill's settings, next to the progress file) holds -10 to 10; missing or invalid means normal speed.
    private static int ReadRate(string progressPath)
    {
        try
        {
            string file = Path.Combine(Path.GetDirectoryName(progressPath), "speech-rate.txt");
            int rate;
            if (File.Exists(file) && int.TryParse(File.ReadAllText(file).Trim(), out rate))
            {
                return Math.Max(-10, Math.Min(10, rate));
            }
        }
        catch (Exception) { }
        return 0;
    }

    private static void Write(string path, string text, int position, int length, bool done)
    {
        try
        {
            string json = "{\"utc\":\"" + DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fff") + "Z\",\"pos\":" + position + ",\"len\":" + length +
                ",\"done\":" + (done ? "true" : "false") + ",\"text\":\"" + Escape(text) + "\"}";
            string temporary = path + ".tmp";
            File.WriteAllText(temporary, json, new UTF8Encoding(false));
            for (int attempt = 0; attempt < 10; attempt++)
            {
                try { File.Copy(temporary, path, true); return; }
                catch (IOException) { System.Threading.Thread.Sleep(10); }
            }
        }
        catch (Exception) { }
    }

    private static string Escape(string value)
    {
        StringBuilder builder = new StringBuilder();
        foreach (char c in value)
        {
            if (c == '"') { builder.Append("\\\""); }
            else if (c == '\\') { builder.Append("\\\\"); }
            else if (c < 32 || c > 126) { builder.Append("\\u").Append(((int)c).ToString("x4")); }
            else { builder.Append(c); }
        }
        return builder.ToString();
    }
}
