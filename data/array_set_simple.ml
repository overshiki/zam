let arr = ccall make_array 2 3 0 in
let _ = ccall array_set 3 arr 0 10 in
let x = ccall array_get 2 arr 0 in
x
