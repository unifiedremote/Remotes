using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

// Standalone console capture. No network listener, credential handling or input injection.
internal static class Bridge {
    static readonly string Data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "UnifiedRemotePreloginBridge");
    static readonly string Exe = System.Reflection.Assembly.GetExecutingAssembly().Location;
    [DllImport("kernel32.dll")] static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("user32.dll", SetLastError=true)] static extern IntPtr OpenInputDesktop(uint f, bool inherit, uint access);
    [DllImport("user32.dll", SetLastError=true)] static extern bool SetThreadDesktop(IntPtr d);
    [DllImport("user32.dll")] static extern IntPtr GetThreadDesktop(uint id);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr d);
    [DllImport("user32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool GetUserObjectInformation(IntPtr h,int index,StringBuilder text,uint size,out uint needed);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X,Y; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    [DllImport("gdi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern IntPtr CreateDC(string driver,string device,string output,IntPtr mode);
    [DllImport("gdi32.dll", SetLastError=true)] static extern bool StretchBlt(IntPtr dest,int x,int y,int w,int h,IntPtr src,int sx,int sy,int sw,int sh,uint rop);
    [DllImport("gdi32.dll")] static extern int SetStretchBltMode(IntPtr dc,int mode);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleBitmap(IntPtr dc,int w,int h);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc,IntPtr obj);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll", SetLastError=true)] static extern bool BitBlt(IntPtr dest,int x,int y,int w,int h,IntPtr src,int sx,int sy,uint op);
    [DllImport("gdi32.dll")] static extern uint SetPixel(IntPtr dc,int x,int y,uint color);
    [DllImport("gdi32.dll")] static extern uint GetPixel(IntPtr dc,int x,int y);
    [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
    [DllImport("advapi32.dll", SetLastError=true)] static extern bool DuplicateTokenEx(IntPtr token,uint access,IntPtr attrs,int level,int type,out IntPtr duplicate);
    [DllImport("advapi32.dll", SetLastError=true)] static extern bool SetTokenInformation(IntPtr token,int info,ref uint value,uint length);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool LookupPrivilegeValue(string system,string name,out long luid);
    [StructLayout(LayoutKind.Sequential, Pack=4)] struct Privilege { public uint Count; public long Luid; public uint Attributes; }
    [DllImport("advapi32.dll", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr token,bool disable,ref Privilege privileges,uint length,IntPtr previous,IntPtr returned);
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct Startup {
        public int Size; public string Reserved,Desktop,Title;
        public uint X,Y,XSize,YSize,XChars,YChars,Fill,Flags;
        public ushort Show,ReservedSize; public IntPtr ReservedPtr,Input,Output,Error;
    }
    [StructLayout(LayoutKind.Sequential)] struct ProcessInfo { public IntPtr Process,Thread; public uint Pid,Tid; }
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool CreateProcessAsUser(IntPtr token,string app,StringBuilder cmd,IntPtr pa,IntPtr ta,bool inherit,uint flags,IntPtr env,string cwd,ref Startup si,out ProcessInfo pi);
    [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr CreateJobObject(IntPtr attrs,string name);
    [StructLayout(LayoutKind.Sequential)] struct BasicLimits {
        public long ProcessTime,JobTime; public uint Flags; public UIntPtr MinWorking,MaxWorking;
        public uint ActiveProcesses; public UIntPtr Affinity; public uint Priority,Scheduling;
    }
    [StructLayout(LayoutKind.Sequential)] struct Counters { public ulong ReadOps,WriteOps,OtherOps,ReadBytes,WriteBytes,OtherBytes; }
    [StructLayout(LayoutKind.Sequential)] struct JobLimits { public BasicLimits Basic; public Counters IO; public UIntPtr ProcessMemory,JobMemory,PeakProcessMemory,PeakJobMemory; }
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool SetInformationJobObject(IntPtr job,int info,ref JobLimits limits,uint size);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool AssignProcessToJobObject(IntPtr job,IntPtr process);
    [DllImport("kernel32.dll", SetLastError=true)] static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr process,uint exit);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h,uint ms);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool MoveFileEx(string from,string to,uint flags);

    static void Check(bool ok,string api) { if(!ok) throw new Win32Exception(Marshal.GetLastWin32Error(),api); }
    static bool IsSystem { get { return WindowsIdentity.GetCurrent().IsSystem; } }
    static uint Session { get { return (uint)Process.GetCurrentProcess().SessionId; } }
    static string DesktopName(IntPtr d) {
        uint length; var s=new StringBuilder(256);
        Check(GetUserObjectInformation(d,2,s,512,out length),"GetUserObjectInformation");
        return s.ToString();
    }
    static void AtomicWrite(string name,byte[] bytes) {
        string dest=Path.Combine(Data,name), temp=dest+".tmp";
        File.WriteAllBytes(temp,bytes);
        Check(MoveFileEx(temp,dest,0x1 | 0x8),"MoveFileEx");
    }
    static void Status(string text) { WriteStatus("status.txt",text); }
    static void WriteStatus(string name,string text) {
        long ms=(long)(DateTime.UtcNow-new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc)).TotalMilliseconds;
        AtomicWrite(name,Encoding.UTF8.GetBytes(ms+" "+text));
    }
    static void ClearFrame() {
        foreach(string name in new string[]{"frame.png","frame-native.jpg","native-status.txt"}) {
            string p=Path.Combine(Data,name); if(File.Exists(p)) File.Delete(p);
        }
    }
    static void Log(string text) {
        string p=Path.Combine(Data,"broker.log");
        if(File.Exists(p) && new FileInfo(p).Length>65536) File.WriteAllText(p,"");
        File.AppendAllText(p,DateTime.UtcNow.ToString("o")+" "+text+Environment.NewLine);
    }
    // Each frame uses a fresh thread: no preexisting windows or hooks prevent desktop attachment.
    static byte[] Capture(out string description) {
        byte[] jpeg; string nativeDescription;
        return Capture(out description,out jpeg,out nativeDescription,true);
    }
    static byte[] Capture(out string description,out byte[] jpeg,out string nativeDescription,bool encodeLegacy) {
        byte[] image=null, nativeImage=null; string desc=null,nativeDesc=null; Exception error=null;
        var thread=new Thread(delegate() {
            IntPtr input=IntPtr.Zero, original=GetThreadDesktop(GetCurrentThreadId()), src=IntPtr.Zero;
            bool attached=false;
            try {
                input=OpenInputDesktop(0,false,0x81);
                Check(input!=IntPtr.Zero,"OpenInputDesktop");
                string before=DesktopName(original), target=DesktopName(input);
                if(before!=target) { Check(SetThreadDesktop(input),"SetThreadDesktop"); attached=true; }
                int sw=GetSystemMetrics(0), sh=GetSystemMetrics(1);
                if(sw<=0 || sh<=0 || sw>32768 || sh>32768) throw new Exception("Invalid display dimensions");
                double ratio=Math.Min(1.0,Math.Min(1280.0/sw,1280.0/sh));
                int w=Math.Max(1,(int)(sw*ratio)), h=Math.Max(1,(int)(sh*ratio));
                src=CreateDC("DISPLAY",null,null,IntPtr.Zero);
                Check(src!=IntPtr.Zero,"CreateDC");
                IntPtr dst=CreateCompatibleDC(src), bitmap=IntPtr.Zero, old=IntPtr.Zero;
                try {
                    Check(dst!=IntPtr.Zero,"CreateCompatibleDC");
                    bitmap=CreateCompatibleBitmap(src,sw,sh); Check(bitmap!=IntPtr.Zero,"CreateCompatibleBitmap");
                    old=SelectObject(dst,bitmap); Check(old!=IntPtr.Zero && old!=new IntPtr(-1),"SelectObject");
                    bool ok=BitBlt(dst,0,0,sw,sh,src,0,0,0x40CC0020);
                    if(!ok) ok=BitBlt(dst,0,0,sw,sh,src,0,0,0x00CC0020);
                    Check(ok,"BitBlt");
                    using(var full=Image.FromHbitmap(bitmap)) {
                        using(var stream=new MemoryStream()) { full.Save(stream,ImageFormat.Jpeg); nativeImage=stream.ToArray(); }
                        if(encodeLegacy) {
                            using(var scaled=new Bitmap(full,w,h))
                            using(var stream=new MemoryStream()) { scaled.Save(stream,ImageFormat.Png); image=stream.ToArray(); }
                        }
                    }
                } finally {
                    if(old!=IntPtr.Zero && old!=new IntPtr(-1)) SelectObject(dst,old);
                    if(bitmap!=IntPtr.Zero) DeleteObject(bitmap);
                    if(dst!=IntPtr.Zero) DeleteDC(dst);
                }
                desc=String.Format("OK session={0} console={1} desktop={2} image={3}x{4} bytes={5}",Session,WTSGetActiveConsoleSessionId(),target,w,h,image==null ? 0 : image.Length);
                Point cursor; bool cursorOk=GetCursorPos(out cursor);
                nativeDesc=String.Format("OK session={0} console={1} desktop={2} image={3}x{4} bytes={5} cursor={6},{7}",
                    Session,WTSGetActiveConsoleSessionId(),target,sw,sh,nativeImage.Length,cursorOk ? cursor.X : -1,cursorOk ? cursor.Y : -1);
            } catch(Exception e) { error=e; }
            finally {
                if(src!=IntPtr.Zero) DeleteDC(src);
                if(attached) SetThreadDesktop(original);
                if(input!=IntPtr.Zero) CloseDesktop(input);
            }
        });
        thread.IsBackground=true; thread.Start();
        if(!thread.Join(15000)) throw new TimeoutException("Capture timeout");
        if(error!=null) throw error;
        description=desc; jpeg=nativeImage; nativeDescription=nativeDesc; return image;
    }
    static void Enable(IntPtr token,string name) {
        var privilege=new Privilege(); privilege.Count=1; privilege.Attributes=2;
        Check(LookupPrivilegeValue(null,name,out privilege.Luid),"LookupPrivilegeValue");
        Check(AdjustTokenPrivileges(token,false,ref privilege,0,IntPtr.Zero,IntPtr.Zero),"AdjustTokenPrivileges");
        int error=Marshal.GetLastWin32Error(); if(error!=0) throw new Win32Exception(error,name);
    }
    static IntPtr Launch(uint session,out IntPtr job) {
        IntPtr token=IntPtr.Zero, primary=IntPtr.Zero; job=IntPtr.Zero; ProcessInfo pi=new ProcessInfo();
        try {
            Check(OpenProcessToken(Process.GetCurrentProcess().Handle,0xF01FF,out token),"OpenProcessToken");
            Enable(token,"SeTcbPrivilege"); Enable(token,"SeAssignPrimaryTokenPrivilege"); Enable(token,"SeIncreaseQuotaPrivilege");
            Check(DuplicateTokenEx(token,0xF01FF,IntPtr.Zero,2,1,out primary),"DuplicateTokenEx");
            Check(SetTokenInformation(primary,12,ref session,4),"SetTokenInformation(SessionId)");
            job=CreateJobObject(IntPtr.Zero,null); Check(job!=IntPtr.Zero,"CreateJobObject");
            var limits=new JobLimits(); limits.Basic.Flags=0x2000; // KILL_ON_JOB_CLOSE
            Check(SetInformationJobObject(job,9,ref limits,(uint)Marshal.SizeOf(limits)),"SetInformationJobObject");
            var si=new Startup(); si.Size=Marshal.SizeOf(si); si.Desktop="winsta0\\default";
            Check(CreateProcessAsUser(primary,Exe,new StringBuilder("\""+Exe+"\" --worker"),IntPtr.Zero,IntPtr.Zero,false,0x08000004,IntPtr.Zero,Path.GetDirectoryName(Exe),ref si,out pi),"CreateProcessAsUser");
            Check(AssignProcessToJobObject(job,pi.Process),"AssignProcessToJobObject");
            Check(ResumeThread(pi.Thread)!=0xFFFFFFFF,"ResumeThread");
            IntPtr process=pi.Process; pi.Process=IntPtr.Zero; return process;
        } catch {
            if(pi.Process!=IntPtr.Zero) TerminateProcess(pi.Process,1);
            if(job!=IntPtr.Zero) { CloseHandle(job); job=IntPtr.Zero; } throw;
        } finally {
            if(pi.Thread!=IntPtr.Zero) CloseHandle(pi.Thread);
            if(pi.Process!=IntPtr.Zero) CloseHandle(pi.Process);
            if(primary!=IntPtr.Zero) CloseHandle(primary);
            if(token!=IntPtr.Zero) CloseHandle(token);
        }
    }
    static void Worker() {
        if(!IsSystem || Session==0 || Session!=WTSGetActiveConsoleSessionId()) throw new Exception("Worker requires SYSTEM in physical console session");
        DateTime lastLegacy=DateTime.MinValue;
        string lastSignature=null;
        while(Session==WTSGetActiveConsoleSessionId()) {
            DateTime started=DateTime.UtcNow;
            bool viewer=false;
            try {
                string heartbeat=Path.Combine(Data,"viewer","active.txt");
                if(File.Exists(heartbeat)) {
                    TimeSpan age=DateTime.UtcNow-File.GetLastWriteTimeUtc(heartbeat);
                    viewer=age>=TimeSpan.Zero && age<TimeSpan.FromSeconds(4);
                }
            } catch(IOException) { }
            try {
                bool legacy=DateTime.UtcNow-lastLegacy>=TimeSpan.FromSeconds(2);
                string description,nativeDescription; byte[] jpeg;
                byte[] png=Capture(out description,out jpeg,out nativeDescription,legacy);
                if(Session!=WTSGetActiveConsoleSessionId()) break;
                string signature;
                using(var hash=SHA256.Create()) { signature=BitConverter.ToString(hash.ComputeHash(jpeg)).Replace("-",""); }
                if(signature!=lastSignature || !File.Exists(Path.Combine(Data,"frame-native.jpg"))) {
                    AtomicWrite("frame-native.jpg",jpeg); lastSignature=signature;
                }
                WriteStatus("native-status.txt",nativeDescription+" key="+signature);
                if(legacy) { AtomicWrite("frame.png",png); Status(description); lastLegacy=DateTime.UtcNow; }
            } catch(Exception e) {
                ClearFrame(); Status("ERROR capture "+e.Message);
                lastSignature=null;
                if(e is TimeoutException) return;
            }
            int interval=viewer ? 250 : 1000;
            int remaining=interval-(int)(DateTime.UtcNow-started).TotalMilliseconds;
            if(remaining>0) Thread.Sleep(remaining);
        }
        ClearFrame();
    }
    static void Broker() {
        if(!IsSystem || Session!=0) throw new Exception("Broker requires SYSTEM in session 0");
        IntPtr worker=IntPtr.Zero, job=IntPtr.Zero; uint serving=0xFFFFFFFF;
        DateTime launched=DateTime.MinValue;
        try {
            ClearFrame(); Status("WAITING console worker"); Log("Broker started");
            while(true) {
                uint console=WTSGetActiveConsoleSessionId();
                string status=Path.Combine(Data,"status.txt");
                bool stale=worker!=IntPtr.Zero && DateTime.UtcNow-launched>TimeSpan.FromSeconds(45) &&
                    (!File.Exists(status) || DateTime.UtcNow-File.GetLastWriteTimeUtc(status)>TimeSpan.FromSeconds(30));
                bool ended=worker!=IntPtr.Zero && WaitForSingleObject(worker,0)!=258;
                if(serving!=console || stale || ended) {
                    if(job!=IntPtr.Zero) { CloseHandle(job); job=IntPtr.Zero; }
                    if(worker!=IntPtr.Zero) WaitForSingleObject(worker,5000);
                    if(worker!=IntPtr.Zero) { CloseHandle(worker); worker=IntPtr.Zero; }
                    ClearFrame(); serving=0xFFFFFFFF;
                }
                if(worker==IntPtr.Zero && console!=0 && console!=0xFFFFFFFF) {
                    try {
                        Status("WAITING launch console="+console);
                        worker=Launch(console,out job); serving=console; launched=DateTime.UtcNow;
                        Log("Worker launched console="+console);
                    } catch(Exception e) { Status("ERROR launch "+e.Message); Log("Launch failed: "+e.Message); }
                }
                Thread.Sleep(5000);
            }
        } finally {
            if(job!=IntPtr.Zero) CloseHandle(job);
            if(worker!=IntPtr.Zero) CloseHandle(worker);
            ClearFrame();
        }
    }
    static void SelfTest() {
        if(Marshal.SizeOf(typeof(Privilege))!=16 || Marshal.OffsetOf(typeof(Privilege),"Luid").ToInt32()!=4 ||
           Marshal.SizeOf(typeof(Startup))!=104 || Marshal.SizeOf(typeof(JobLimits))!=144)
            throw new Exception("Unexpected x64 native structure layout");
        IntPtr src=CreateDC("DISPLAY",null,null,IntPtr.Zero), dst=IntPtr.Zero, bitmap=IntPtr.Zero, old=IntPtr.Zero;
        try {
            Check(src!=IntPtr.Zero,"CreateDC"); dst=CreateCompatibleDC(src); Check(dst!=IntPtr.Zero,"CreateCompatibleDC");
            bitmap=CreateCompatibleBitmap(src,16,16); Check(bitmap!=IntPtr.Zero,"CreateCompatibleBitmap");
            old=SelectObject(dst,bitmap); Check(old!=IntPtr.Zero && old!=new IntPtr(-1),"SelectObject");
            Check(SetPixel(dst,0,0,0x000000FF)!=0xFFFFFFFF,"SetPixel");
            Check(BitBlt(dst,1,1,1,1,dst,0,0,0x00CC0020),"Synthetic BitBlt");
            if(GetPixel(dst,1,1)!=0x000000FF) throw new Exception("Synthetic pixel mismatch");
            using(var b=Image.FromHbitmap(bitmap))
            using(var s=new MemoryStream()) {
                b.Save(s,ImageFormat.Png); s.Position=0;
                using(var decoded=new Bitmap(s)) if(decoded.GetPixel(1,1).ToArgb()!=Color.Red.ToArgb()) throw new Exception("PNG roundtrip mismatch");
                using(var jpg=new MemoryStream()) {
                    b.Save(jpg,ImageFormat.Jpeg); jpg.Position=0;
                    using(var decoded=new Bitmap(jpg)) if(decoded.Width!=16 || decoded.Height!=16) throw new Exception("JPEG roundtrip mismatch");
                }
            }
        } finally {
            if(old!=IntPtr.Zero && old!=new IntPtr(-1)) SelectObject(dst,old);
            if(bitmap!=IntPtr.Zero) DeleteObject(bitmap);
            if(dst!=IntPtr.Zero) DeleteDC(dst);
            if(src!=IntPtr.Zero) DeleteDC(src);
        }
        Console.WriteLine("SELFTEST OK: native memory copy, x64 structures, PNG and JPEG roundtrips; no screen image saved");
    }
    static int Main(string[] args) {
        try {
            string mode=args.Length==1 ? args[0] : "";
            if(mode=="--self-test") SelfTest();
            else if(mode=="--probe") { string desc; Capture(out desc); Console.WriteLine(desc+" saved=false physical="+(Session==WTSGetActiveConsoleSessionId())); }
            else if(mode=="--broker") Broker();
            else if(mode=="--worker") Worker();
            else { Console.WriteLine("Modes: --self-test, --probe (no image saved), --broker (SYSTEM/session 0), --worker (SYSTEM/console)"); return 2; }
            return 0;
        } catch(Exception e) { Console.Error.WriteLine("ERROR "+e.Message); return 1; }
    }
}
