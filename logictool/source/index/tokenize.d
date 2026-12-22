module index.tokenize;
import memory;
import block;

bool tokenByte(char c)
{
    return c >= 128 || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9';
}
void tokenize(T)(string s, ubyte mask, ref T terms)
{
    size_t i;
    while (i < s.length)
    {
        if (!tokenByte(s[i])) { i++; continue; }
        auto start = i;
        bool fold;
        while (i < s.length && tokenByte(s[i]))
        {
            if (s[i] >= 'A' && s[i] <= 'Z') fold = true;
            i++;
        }
        auto word = s[start .. i];
        static if (is(T == TokenCount)) terms.words++;
        else if (fold)
        {
            auto lower = alloc!char(word.length);
            foreach (k, c; word) lower[k] = cast(char)(c >= 'A' && c <= 'Z' ? c+32 : c);
            word = cast(string)lower;
        }
        static if (is(T == Map!ubyte)) terms.entry(word) |= mask;
        else static if (!is(T == TokenCount)) terms.add(word,mask);
    }
}
struct TokenCount { size_t words; }

void termsOf(T)(ref Block b, ref T terms)
{
    tokenize(b.id,1,terms);
    tokenize(b.title,2,terms);
    foreach (word; b.keywords) tokenize(word,4,terms);
    tokenize(b.feature,8,terms);
    tokenize(b.description,16,terms);
}
