let rec sum n acc =
  if n <= 0 then acc
  else sum (n - 1) (acc + n)
in
sum 3 0
