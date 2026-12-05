module github.com/Huan-Xee/PasteBack/windows

go 1.26.4

require (
	github.com/danlock/gogosseract v0.0.11-0ad3421 // indirect
	github.com/danlock/pkg v0.0.17-a9828f2 // indirect
	github.com/jerbob92/wazero-emscripten-embind v1.3.0 // indirect
	github.com/tetratelabs/wazero v1.5.0 // indirect
	golang.org/x/exp v0.0.0-20231006140011-7918f672742d // indirect
	golang.org/x/text v0.13.0 // indirect
)

replace github.com/danlock/pkg => ./internal/errorcompat
