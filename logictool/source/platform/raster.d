module platform.raster;
import memory;
import json;
import platform.os;

version (Windows)
{
    import platform.windows;
    private struct Bitmap
    {
        uint size = 40;
        int width, height;
        ushort planes = 1, depth = 32;
        uint compression, bytes, x, y, colors, important;
    }
    private struct Extent { int width, height; }
    private extern(Windows)
    {
        Handle CreateCompatibleDC(Handle);
        Handle CreateDIBSection(Handle,Bitmap*,uint,void**,Handle,uint);
        Handle SelectObject(Handle,Handle);
        Handle CreateFontW(int,int,int,int,int,uint,uint,uint,uint,uint,uint,uint,uint,Wide);
        int DeleteObject(Handle);
        int DeleteDC(Handle);
        int TextOutW(Handle,int,int,Wide,int);
        int SetBkMode(Handle,int);
        uint SetTextColor(Handle,uint);
        int GetTextExtentExPointW(Handle,Wide,int,int,int*,int*,Extent*);
        int GdiFlush();
    }
    __gshared Handle dc, normal, bold, bitmap;

    void releaseCanvas()
    {
        version (Windows) if (dc) DeleteDC(dc);
        if (bitmap) DeleteObject(bitmap);
        if (normal) DeleteObject(normal);
        if (bold) DeleteObject(bold);
        dc = bitmap = normal = bold = null;
    }
    void setupCanvas()
    {
        dc = CreateCompatibleDC(null);
        normal = CreateFontW(-19,0,0,0,400,0,0,0,1,0,0,4,0,"Segoe UI"w.ptr);
        bold = CreateFontW(-20,0,0,0,700,0,0,0,1,0,0,4,0,"Segoe UI"w.ptr);
        if (!dc || !normal || !bold) releaseCanvas();
        if (dc) SetBkMode(dc,1);
    }
}
else
{
    void releaseCanvas() {}
    void setupCanvas() {}
}

size_t fit(string text, int width, bool strong)
{
    size_t limit = boundary(text,cast(size_t)width*4);
    auto mark = used;
    scope(exit) used = mark;
    version (Windows) if (dc)
    {
        SelectObject(dc,strong ? bold : normal);
        auto w = utf16(text[0 .. limit]);
        Extent size;
        int n;
        if (GetTextExtentExPointW(dc,w.ptr,cast(int)w.length-1,width,&n,null,&size) && n)
        {
            if (w[n-1] >= 0xd800 && w[n-1] < 0xdc00) n--;
            if (n) return utf8(w.ptr,n).length;
        }
    }
    return boundary(text,width/12);
}
private enum glyphs = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_/:()[]+!?=,#'\"<>|*\\";
private immutable uint[] shapes = [
    0x0e11_1f11,0x1e11_1e11,0x0f10_1010,0x1e11_1111,0x1f10_1e10,0x1f10_1e10,
    0x0f10_1711,0x1111_1f11,0x0e04_0404,0x0702_0212,0x1112_1c12,0x1010_1010,
    0x111b_1511,0x1119_1513,0x0e11_1111,0x1e11_1e10,0x0e11_1115,0x1e11_1e12,
    0x0f10_0e01,0x1f04_0404,0x1111_1111,0x1111_110a,0x1111_151b,0x110a_040a,
    0x110a_0404,0x1f02_0408,0x0e13_1519,0x040c_0404,0x1e01_0e10,0x1e01_0e01,
    0x0206_0a1f,0x1f10_1e01,0x0e10_1e11,0x1f01_0204,0x0e11_0e11,0x0e11_0f01,
    0,0x0000_1f00,0,0x0102_0408,0x0004_0004,0x0204_0404,0x0804_0404,
    0x0604_0404,0x0c04_0404,0x0004_0e04,0x0404_0400,0x0e11_0200,0x001f_001f,
    0x0000_0004,0x0a1f_0a1f,0x0404_0000,0x0a0a_0000,0x0204_0804,0x0804_0204,
    0x0404_0404,0x000a_040a,0x1008_0402
];
private immutable ubyte[] bottoms = [
    17,30,15,30,31,16,15,17,14,12,17,31,17,17,14,16,15,17,30,4,14,4,17,17,4,31,
    14,14,31,30,2,30,14,8,14,14,4,0,31,16,0,2,8,6,12,0,4,4,0,8,10,0,0,2,8,4,0,1
];

struct Raster
{
    int width, height;
    uint[] pixels;
    void create(int w,int h)
    {
        width = w; height = h;
        version (Windows) if (dc)
        {
            Bitmap spec;
            spec.width = w; spec.height = -h;
            void* bits;
            bitmap = CreateDIBSection(dc,&spec,0,&bits,null,0);
            if (bitmap && bits)
            {
                SelectObject(dc,bitmap);
                pixels = (cast(uint*)bits)[0 .. w*h];
            }
            else releaseCanvas();
        }
        if (!pixels.length) pixels = alloc!uint(w*h);
        pixels[] = 0xeff3f7;
    }
    void rect(int x,int y,int w,int h,uint color)
    {
        if (x < 0 || y < 0 || w < 0 || h < 0 || x+w > width || y+h > height)
            fail("IO_ERROR","Graph layout exceeds page bounds.");
        foreach (row; y .. y+h) pixels[row*width+x .. row*width+x+w] = color;
    }
    void text(int x,int y,string s,uint color,bool strong = false)
    {
        version (Windows) if (dc)
        {
            auto mark = used;
            auto w = utf16(s);
            SelectObject(dc,strong ? bold : normal);
            SetTextColor(dc,(color&255)<<16 | (color&0xff00) | (color>>16));
            int ok = TextOutW(dc,x,y,w.ptr,cast(int)w.length-1);
            used = mark;
            if (ok) return;
        }
        foreach (char c; s)
        {
            if ((c&192) == 128) continue;
            if (c >= 'a' && c <= 'z') c -= 32;
            if (c != ' ')
            {
                size_t i;
                while (i < glyphs.length && glyphs[i] != c) i++;
                if (i >= shapes.length || i >= bottoms.length) i = 47;
                foreach (row; 0 .. 5)
                {
                    auto bits = row == 4 ? bottoms[i] : shapes[i] >> (24-row*8);
                    foreach (col; 0 .. 5)
                        if (bits & (16 >> col)) rect(x+col*2,y+row*3+3,2,3,color);
                }
            }
            x += 12;
        }
    }
    void finish() { version (Windows) if (dc) GdiFlush(); }
}
