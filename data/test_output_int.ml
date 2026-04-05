let stdout = ccall open_descriptor 1 1 in
let _ = ccall output_int 2 stdout 42 in
let _ = ccall flush 1 stdout in
0
