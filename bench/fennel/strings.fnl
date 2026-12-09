;; Build strings with .., string.format and table.concat, then scan them with gmatch.
(fn run [n]
  (local parts [])
  (for [i 1 n]
    (var line "")
    (for [j 1 8]
      (set line (.. line (tostring (+ i j)) " ")))
    (table.insert parts (string.format "%d:%s" i line)))
  (local text (table.concat parts "\n"))
  (var digits 0)
  (each [word (string.gmatch text "%d+")]
    (set digits (+ digits (length word))))
  (+ (length text) digits))

(print (string.format "strings(150000) = %d" (run 150000)))
