module png;
import memory;
import platform.os;
import platform.raster;
import storage.format : crc32;

private void big(ref Buffer b, uint n)
{
    foreach_reverse (i; 0 .. 4) b.put(cast(char)(n >> (8*i)));
}
private void chunk(Handle file, string kind, string data)
{
    Buffer part;
    part.big(cast(uint)data.length);
    part.add(kind);
    part.big(crc32(data,crc32(kind)));
    write(file,part.str[0 .. 8]);
    write(file,data);
    write(file,part.str[8 .. $]);
}
void exportPng(ref Raster image, string path)
{
    image.finish();
    auto file = openFile(path,true,true);
    write(file,"\x89PNG\r\n\x1a\n");
    Buffer header;
    header.big(image.width);
    header.big(image.height);
    header.add("\x08\x02\x00\x00\x00");
    chunk(file,"IHDR",header.str);
    uint a = 1, b;
    Buffer frame;
    frame.bytes.reserve(65548);
    frame.add("\x78\x01");
    int line = 1 + image.width*3;
    int rows = 65535 / line;
    for (int y; y < image.height; y += rows)
    {
        auto mark = used;
        bool last = y+rows >= image.height;
        int stop = last ? image.height : y+rows;
        int size = line*(stop-y);
        frame.put(cast(char)last);
        frame.integer(size,2);
        frame.integer(65535-size,2);
        auto start = frame.length;
        foreach (row; y .. stop)
        {
            frame.put(0);
            foreach (rgb; image.pixels[row*image.width .. (row+1)*image.width])
            {
                frame.put(cast(char)(rgb>>16));
                frame.put(cast(char)(rgb>>8));
                frame.put(cast(char)rgb);
            }
        }
        foreach (c; frame.str[start .. $])
        {
            a = (a+c)%65521;
            b = (b+a)%65521;
        }
        if (last) frame.big((b<<16) | a);
        chunk(file,"IDAT",frame.str);
        frame.bytes.length = 0;
        used = mark;
    }
    chunk(file,"IEND",null);
    flush(file);
    close(file);
}
