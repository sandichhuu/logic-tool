module skills;
import memory;
import platform.os;

private string existing(string path)
{
    auto flags = attributes(path);
    if (flags == uint.max) return null;
    if (flags & 0x410) fail("IO_ERROR", join("Unsafe file ", path));
    auto file = openFile(path);
    auto data = mapFile(file);
    close(file);
    return data;
}

private void replaceFile(string path, string data)
{
    auto temporary = staging("skill.tmp");
    auto file = openFile(temporary, true, true);
    write(file, data);
    flush(file);
    close(file);
    publish(temporary, path);
}

private bool hasLine(string data, string expected)
{
    if (starts(data, "\xEF\xBB\xBF")) data = data[3 .. $];
    while (data.length)
    {
        size_t end;
        while (end < data.length && data[end] != '\n') ++end;
        auto line = data[0 .. end];
        while (line.length && (line[$-1] == '\r' || line[$-1] == ' ' || line[$-1] == '\t'))
            line = line[0 .. $-1];
        if (line == expected) return true;
        if (end == data.length) break;
        data = data[end+1 .. $];
    }
    return false;
}

void initSkills(ref Buffer fields)
{
    enum rules = [
        "- Use Logic Tool when scouting the repository: start with its index to locate relevant behavior, then verify findings against the source code.",
        "- After every code change, update the affected Logic Tool logic blocks to reflect the current behavior, following `.agents/skills/logictool/SKILL.md`.",
        "- Before editing logic, recall memories from the affected Logic Tool blocks and verify the applicable behaviors before finishing, following `.agents/skills/logictool/SKILL.md`.",
        "- Canonical project skills live in `.agents/skills/` (for example, `.agents/skills/logictool/SKILL.md`)."
    ];
    auto path = local("AGENTS.md");
    auto original = existing(path);
    string newline = "\n";
    foreach (i, c; original)
        if (c == '\n')
        {
            if (i && original[i-1] == '\r') newline = "\r\n";
            break;
        }
    Buffer missing;
    uint added, updated;
    static foreach (rule; rules)
        if (!hasLine(original, rule))
        {
            missing.add(rule);
            missing.add(newline);
            ++added;
        }
    static foreach (base; [".agents", ".claude", ".cursor"])
    {
        directory(local(base));
        directory(local(base ~ "/skills"));
        directory(local(base ~ "/skills/logictool"));
        directory(local(base ~ "/skills/logictool/agents"));
        static foreach (name; ["SKILL.md", "agents/openai.yaml"])
        {{
            auto target = local(base ~ "/skills/logictool/" ~ name);
            enum content = import("logictool/" ~ name);
            if (existing(target) != content)
            {
                replaceFile(target, content);
                ++updated;
            }
        }}
    }
    if (added)
    {
        Buffer output;
        output.add(original);
        if (original.length && original[$-1] != '\n') output.add(newline);
        output.add(missing.str);
        replaceFile(path, output.str);
    }
    fields.add(",\"filesUpdated\":"); fields.num(updated);
    fields.add(",\"instructionsAdded\":"); fields.num(added);
}
