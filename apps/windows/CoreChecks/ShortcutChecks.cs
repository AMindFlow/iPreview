using System.Text.Json;
using IPreview;

internal static class ShortcutChecks
{
    public static void Run()
    {
        var defaults = new Shortcuts();
        Shortcut[] Lookup(string query) =>
            Shortcuts.Actions.Where(action => defaults.Matches(action, query)).Select(action => action.Id).ToArray();
        Check(Lookup("Ctrl+1").SequenceEqual([Shortcut.ListView, Shortcut.Files]), "lookup across scenes");
        Check(Lookup("ctrl+shift+f").SequenceEqual([Shortcut.FindAll]), "exact chord");
        Check(Lookup("画廊").Contains(Shortcut.GalleryView) && Lookup("Space").Contains(Shortcut.Play), "name or key");
        foreach (var chord in new[] { "Ctrl+1", "Ctrl+Shift+F", "F2" })
            Check(Shortcuts.IsLookupCombination(chord), chord);
        foreach (var chord in new[] { "A", "Ctrl+A", "Ctrl+C", "Ctrl+V", "Ctrl+Z", "Ctrl+←" })
            Check(!Shortcuts.IsLookupCombination(chord), chord);
        Check(Shortcuts.Actions.Length == Enum.GetValues<Shortcut>().Length - 1, "missing action");
        foreach (var action in Shortcuts.Actions)
        {
            var map = new Shortcuts();
            Check(map.Resolve(action.Scenes, action.Default) == action.Id, action.Title);
            Check(map.Change(action.Id, "Ctrl+K") == null, action.Title);
            Check(map.Matches(action, "Ctrl+K") && !map.Matches(action, action.Default), "lookup current binding");
            var saved = map.Save();
            Check(saved.Contains(action.Id.ToString()), "stable action name");
            var restored = Shortcuts.Load(saved);
            Check(restored.Resolve(action.Scenes, "Ctrl+K") == action.Id &&
                restored.Resolve(action.Scenes, action.Default) == Shortcut.None, action.Title);
            Check(restored.Change(action.Id, action.Default) == null && restored.Save() == defaults.Save(), "reset");
        }

        Check(defaults.Resolve(ShortcutScene.Library, "Ctrl+1") == Shortcut.ListView &&
            defaults.Resolve(ShortcutScene.Search, "Ctrl+1") == Shortcut.Files, "default overlap");
        Check(defaults.Change(Shortcut.Directories, "Ctrl+1")?.Contains("仅文件") == true &&
            defaults[Shortcut.Directories] == "Ctrl+2", "conflict must name owner");
        foreach (var chord in new[] { "A", "Ctrl+A", "Ctrl+C", "Ctrl+V", "Ctrl+Z", "Ctrl+←", "Alt+F4", "Win+R", "Tab", "Ctrl+Space" })
            Check(defaults.Change(Shortcut.FindAll, chord) != null && defaults[Shortcut.FindAll] == "Ctrl+Shift+F", chord);
        Check(defaults.Change(Shortcut.Find, "Ctrl+1") != null, "global command conflicts");
        Check(defaults.Change(Shortcut.SwitchPane, "F2") == null &&
            defaults.Change(Shortcut.WorkPlay, "F2") != null, "all work panes share pane switching");
        Check(defaults.Change(Shortcut.FocusSettings, "Ctrl+Shift+K") == null &&
            defaults.Change(Shortcut.PhotoSort, "Ctrl+Shift+K") == null, "exclusive panes can reuse");
        Check(defaults.Change(Shortcut.GalleryView, "F2") == null &&
            defaults.Change(Shortcut.Icons, "Ctrl+2") == null &&
            defaults.Change(Shortcut.GalleryView, "Ctrl+2") != null, "reset checks conflict");
        var persisted = Shortcuts.Load(defaults.Save());
        Check(persisted.Change(Shortcut.GalleryView, "F3") == null && persisted[Shortcut.Icons] == "Ctrl+2",
            "changing one action preserves others");
        foreach (var malformed in new[] { "null", "{\"Find\":\"Ctrl+C\"}", "{\"Find\":\"Ctrl+1\"}", "{\"Find\":null}" })
        {
            try { Shortcuts.Load(malformed); }
            catch (JsonException) { continue; }
            throw new InvalidOperationException("Accepted invalid shortcut preferences.");
        }
    }

    private static void Check(bool success, string message)
    {
        if (!success) throw new InvalidOperationException($"Shortcut check failed: {message}");
    }
}
