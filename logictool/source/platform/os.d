module platform.os;
public import platform.paths;
public import platform.execution;
version (Windows) public import platform.winio;
else public import platform.posixio;
