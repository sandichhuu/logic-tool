module graph;
import memory;
import platform.os;
import platform.raster;
import png;
import json;
import storage.format;
import storage.records;
import block;
import cli;
import index.postings;

private enum cardWidth = 720, labelWidth = 194, top = 112, bottom = 3400, step = 29;
private enum navy = 0x142d45, accent = 0x076f6a, ink = 0x24394d;
private struct Shared
{
    size_t count, number, firstPage, lastPage;
    size_t sheet;
    int first, last, anchor, leftTrack, bridge;
    int[2] rightTrack;
    uint color;
}
private struct Line
{
    string value;
    uint color;
    bool strong;
    Shared* link;
}
private struct Card
{
    string id;
    Line[] lines;
    int column, y;
    bool continuation;
    int height() { return 62+step*cast(int)lines.length; }
}
private struct Sheet
{
    Vec!Card cards;
    int columns, height;
}
private bool byFeature(Block a, Block b)
{
    return a.feature == b.feature ? before(a.id,b.id) : before(a.feature,b.feature);
}
private void wrap(ref Vec!Line lines,string text,uint color,bool strong = false,Shared* link = null)
{
    while (text.length)
    {
        size_t len;
        while (len < text.length && text[len] != '\n' && text[len] != '\r') len++;
        auto s = text[0 .. len];
        if (!len) lines.add(Line("",color,strong));
        while (s.length)
        {
            auto n = fit(s,cardWidth-48,strong);
            if (n < s.length)
            {
                size_t k = n;
                while (k > n/2 && s[k-1] != ' ' && s[k-1] != '/') k--;
                if (k > n/2) n = k;
            }
            if (!n) fail("IO_ERROR","Cannot measure text.");
            lines.add(Line(s[0 .. n],color,strong,link));
            link = null;
            s = s[n .. $];
        }
        if (len == text.length) break;
        if (text[len] == '\r' && len+1 < text.length && text[len+1] == '\n') len++;
        text = text[len+1 .. $];
    }
}
private struct Gutter
{
    int left, right, nodeX;

    int pitch(int count) const { return count <= 36 ? 6 : count <= 72 ? 3 : 2; }
    int arrange(int edge)
    {
        nodeX = edge+12+left*pitch(left);
        return nodeX+(left ? labelWidth : 0)+12+right*pitch(right);
    }
    int leftX(int track) const { return nodeX-6-track*pitch(left); }
    int rightX(int track) const { return nodeX+(left ? labelWidth : 0)+6+track*pitch(right); }
}

private struct Routes
{
    Gutter[3] gutters;
    int[3] x;
    int width, extra;
    Vec!(Shared*) nodes;

    void measure(ref Sheet page,size_t number)
    {
        static immutable uint[] palette = [accent,0x81539a,0x355996,0xa34c2c,0x507128,0x9b4264];
        foreach (ref card; page.cards.items)
        {
            int mid = card.y+30;
            foreach (ref line; card.lines)
            {
                if (auto link = line.link)
                {
                    if (link.sheet != number)
                    {
                        link.sheet = number;
                        link.first = card.column;
                        link.anchor = mid;
                        link.leftTrack = gutters[card.column].left++;
                        link.color = palette[(link.number-1)%palette.length];
                        nodes.add(link);
                    }
                    link.last = card.column;
                }
                mid += step;
            }
        }
        foreach (link; nodes.items)
        {
            foreach (gap; link.first .. link.last)
                link.rightTrack[gap] = gutters[gap].right++;
            if (link.last-link.first == 2)
            {
                link.bridge = 102+extra;
                extra += 5;
            }
        }
        int edge = 32;
        foreach (column; 0 .. page.columns)
        {
            x[column] = edge;
            edge = gutters[column].arrange(edge+cardWidth);
        }
        width = edge+24 < 1140 ? 1140 : edge+24;
    }

    void drawNodes(ref Raster image)
    {
        foreach (link; nodes.items)
        {
            auto gutter = &gutters[link.first];
            int mid = link.anchor+extra;
            int node = gutter.nodeX;
            int rail = gutter.leftX(link.leftTrack);
            image.rect(rail,mid,node-rail,2,link.color);
            if (link.first < link.last)
            {
                int right = gutter.rightX(link.rightTrack[link.first]);
                image.rect(node+labelWidth,mid,right-node-labelWidth+1,2,link.color);
                if (link.last-link.first == 2)
                {
                    int far = gutters[1].rightX(link.rightTrack[1]);
                    image.rect(right,link.bridge,1,mid-link.bridge+1,link.color);
                    image.rect(right,link.bridge,far-right+1,2,link.color);
                }
            }
            auto label = join("S",decimal(link.number)," / ",decimal(link.count)," owners");
            if (link.firstPage != link.lastPage)
                label = join("S",decimal(link.number)," / pp. ",decimal(link.firstPage),"-",decimal(link.lastPage));
            image.rect(node,mid-13,labelWidth,26,link.color);
            image.text(node+8,mid-14,label,0xffffff,true);
        }
    }

    void connect(ref Raster image, Shared* link, int column, int mid)
    {
        int anchor = link.anchor+extra;
        int rail;
        if (column == link.first)
        {
            int edge = x[column]+cardWidth;
            rail = gutters[column].leftX(link.leftTrack);
            image.rect(edge,mid,rail-edge+1,2,link.color);
        }
        else
        {
            int gap = column-1;
            rail = gutters[gap].rightX(link.rightTrack[gap]);
            image.rect(rail,mid,x[column]-rail,2,link.color);
            if (gap != link.first) anchor = link.bridge;
        }
        if (mid < anchor) swap(mid,anchor);
        image.rect(rail,anchor,1,mid-anchor+1,link.color);
    }
}

private struct Layout
{
    Map!(Shared*) scripts;
    Vec!Sheet pages;
    size_t sharedCount, edges;
    int column, y;
    void newColumn()
    {
        if (!pages.length || column == 2)
        {
            pages.add(Sheet.init);
            column = 0;
        }
        else column++;
        y = top;
    }
    void arrange(Block[] blocks)
    {
        foreach (ref b; blocks) foreach (path; b.scripts)
        {
            if (!scripts.get(path)) scripts.entry(path) = alloc!Shared(1).ptr;
            (*scripts.get(path)).count++;
        }
        sort!byFeature(blocks);
        string group;
        foreach (ref b; blocks)
        {
            if (group != b.feature)
            {
                group = b.feature;
                newColumn();
            }
            Vec!Line lines;
            lines.wrap(b.feature,accent,true);
            lines.wrap(b.title,navy,true);
            lines.wrap(b.description,ink);
            lines.wrap("SCRIPTS",0x597286,true);
            foreach (path; b.scripts)
            {
                auto link = *scripts.get(path);
                if (link.count > 1)
                {
                    if (!link.number) link.number = ++sharedCount;
                    edges++;
                    lines.wrap(join("S",decimal(link.number),"  ",path),accent,false,link);
                }
                else lines.wrap(path,0x46617b);
            }
            bool continuation;
            auto remaining = lines.items;
            while (remaining.length)
            {
                Vec!Line heading;
                heading.wrap(continuation ? join(b.id,"  (continued)") : b.id,navy,true);
                int fixed = 62 + cast(int)heading.length*step;
                if (y+fixed+step > bottom ||
                    (y != top && y+fixed+remaining.length*step > bottom && top+fixed+remaining.length*step <= bottom))
                    newColumn();
                size_t count = (bottom-y-fixed)/step;
                if (count > remaining.length) count = remaining.length;
                foreach (ref item; remaining[0 .. count])
                {
                    auto link = item.link;
                    if (link)
                    {
                        if (!link.firstPage) link.firstPage = pages.length;
                        link.lastPage = pages.length;
                    }
                    heading.add(item);
                }
                auto card = Card(b.id,heading.items,column,y,continuation);
                auto page = &pages.data[pages.length-1];
                page.cards.add(card);
                page.columns = column+1;
                y += card.height+18;
                if (page.height < y) page.height = y;
                remaining = remaining[count .. $];
                continuation = true;
            }
        }
        if (!pages.length) pages.add(Sheet.init);
    }
    void render(ref Sheet page,size_t number,ulong revision,string path)
    {
        Raster image;
        Routes routes;
        routes.measure(page,number);
        image.create(routes.width,page.height ? page.height+routes.extra+24 : 270);
        image.rect(0,0,image.width,90,navy);
        image.text(32,15,join("LOGICTOOL    /    Revision ",decimal(revision),"    /    Page ",decimal(number)," of ",decimal(pages.length)),0xffffff,true);
        image.text(32,49,"Blocks grouped by feature     |     S = shared script     |     Links show file ownership",0xbdd9e4);
        if (!page.cards.length) image.text(36,144,"No matching blocks",ink,true);
        routes.drawNodes(image);
        foreach (ref card; page.cards.items)
        {
            int x = routes.x[card.column];
            int y = card.y+routes.extra;
            image.rect(x,y,cardWidth,card.height,0xffffff);
            image.rect(x,y,5,card.height,accent);
            int row = y+18;
            foreach (ref line; card.lines)
            {
                image.text(x+22,row,line.value,line.link ? line.link.color : line.color,line.strong);
                if (line.link) routes.connect(image,line.link,card.column,row+12);
                row += step;
            }
            image.text(x+22,row+4,join("Page ",decimal(number),"   /   ",decimal(pages.length)),0x728599);
        }
        exportPng(image,path);
        releaseCanvas();
    }
}
void graph(ref Index db, ref Request req, ref Buffer result)
{
    Map!bool selected;
    if (req.id.length)
    {
        auto id = db.resolve(req.id);
        if (id) foreach (path; db.record(id).preview.paths)
            foreach (name; db.related(path)) selected.entry(name) = true;
    }
    Vec!Block blocks;
    foreach (i,ref segment; db.segments)
    {
        auto names = segment.table(Table.names);
        foreach (k; 0 .. names.length)
        {
            auto r = names.row(k);
            auto id = r.field(128);
            if (req.id.length && !selected.get(id)) continue;
            auto n = r.integer();
            if (!db.latest(n,i)) continue;
            auto b = db.record(n).read();
            if (!req.feature.length || req.feature == b.feature) blocks.add(b);
        }
    }
    setupCanvas();
    Layout layout;
    layout.arrange(blocks.items);
    directory(local("temp"));
    directory(local("temp/debug"));
    auto folder = uniqueRun("temp/debug",join(decimal(db.revision),"-"));
    Vec!string names, sources;
    foreach (i,ref page; layout.pages.items)
    {
        auto name = layout.pages.length == 1 ? "graph.png" : join("graph-",decimal(i+1),".png");
        names.add(join(folder,"/",name));
        sources.add(staging(name));
        auto mark = used;
        layout.render(page,i+1,db.revision,sources.data[i]);
        used = mark;
        if (i+1 < layout.pages.length) setupCanvas();
    }
    foreach (i,name; names.items) publish(sources.data[i],local(name));
    result.add(",\"nodeCount\":"); result.num(blocks.length+layout.sharedCount);
    result.add(",\"edgeCount\":"); result.num(layout.edges);
    result.add(",\"images\":"); result.array(names.items);
}
