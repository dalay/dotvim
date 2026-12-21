" ~/.vim/opencode.vim — интеграция OpenCode с классическим Vim
" Требования: Vim 8.2+ с +terminal +job +channel, opencode в $PATH

if exists('g:loaded_opencode_vim')
  finish
endif
let g:loaded_opencode_vim = 1

" Настройки (можно переопределить в .vimrc до source этого файла)
let g:opencode_position  = get(g:, 'opencode_position', 'right')  " 'right' или 'bottom'
let g:opencode_size      = get(g:, 'opencode_size', 0.35)         " доля экрана для панели TUI
let g:opencode_answer_h  = get(g:, 'opencode_answer_height', 12)  " высота окна ответа
let g:opencode_cmd       = get(g:, 'opencode_cmd', 'opencode')
let g:opencode_model     = get(g:, 'opencode_model', '')             " '', или provider/model[#variant] — для opencode run
let g:opencode_max_lines = get(g:, 'opencode_max_lines', 400)

let s:term_buf = -1
let s:out_buf  = -1
let s:job      = 0
let s:ask_seq  = 0

" ------------------------------------------------------------ TUI-панель

function! s:TermRunning() abort
  if s:term_buf < 1 || !bufexists(s:term_buf)
    return 0
  endif
  let job = term_getjob(s:term_buf)
  return !empty(job) && job_status(job) ==# 'run'
endfunction

function! s:NewTerminal() abort
  if s:term_buf > 0 && bufexists(s:term_buf)
    execute 'silent! bwipeout ' . s:term_buf
  endif

  if g:opencode_position ==# 'bottom'
    let h = max([5, float2nr(&lines * g:opencode_size)])
    execute 'botright ' . h . 'new'
  else
    let w = max([40, float2nr(&columns * g:opencode_size)])
    execute 'botright ' . w . 'vnew'
  endif

  let s:term_buf = term_start([g:opencode_cmd], {
        \ 'curwin': 1,
        \ 'cwd': getcwd(),
        \ 'term_finish': 'close',
        \ 'term_name': 'opencode',
        \ 'norestore': 1,
        \ })

  setlocal bufhidden=hide
  setlocal nonumber norelativenumber nolist nowrap signcolumn=no
  if g:opencode_position ==# 'bottom'
    setlocal winfixheight
  else
    setlocal winfixwidth
  endif
endfunction

function! OpenCodeToggle() abort
  if !has('terminal') || !has('job')
    echohl ErrorMsg | echomsg 'opencode.vim: нужен Vim с +terminal и +job' | echohl None
    return
  endif

  " 1. Панель открыта в текущей вкладке — спрятать (процесс продолжит работать)
  let winnr = (s:term_buf > 0 && bufexists(s:term_buf)) ? bufwinnr(s:term_buf) : -1
  if winnr > 0
    execute winnr . 'wincmd w'
    close
    return
  endif

  " 2. Панель открыта в другой вкладке — перейти туда
  if s:term_buf > 0 && bufexists(s:term_buf)
    let wins = win_findbuf(s:term_buf)
    if !empty(wins)
      call win_gotoid(wins[0])
      return
    endif
  endif

  " 3. Процесс жив, но окно скрыто — показать его снова
  if s:TermRunning()
    if g:opencode_position ==# 'bottom'
      let h = max([5, float2nr(&lines * g:opencode_size)])
      execute 'botright ' . h . 'sbuffer ' . s:term_buf
      setlocal winfixheight
    else
      let w = max([40, float2nr(&columns * g:opencode_size)])
      execute 'botright vertical sbuffer ' . s:term_buf
      execute 'vertical resize ' . w
      setlocal winfixwidth
    endif
    return
  endif

  " 4. Запустить новый экземпляр
  call s:NewTerminal()
endfunction

" ------------------------------------------------------------ разовые запросы

function! s:Target(lnum1, lnum2) abort
  let file = expand('%:p')
  let name = empty(file) ? '[без имени]' : fnamemodify(file, ':~:.')
  return printf('%s:%d-%d', name, a:lnum1, a:lnum2)
endfunction

function! s:BuildPrompt(lnum1, lnum2, question) abort
  let file = expand('%:p')
  let total = a:lnum2 - a:lnum1 + 1
  let lines = getline(a:lnum1, a:lnum2)
  let truncated = 0
  if len(lines) > g:opencode_max_lines
    let lines = lines[: g:opencode_max_lines - 1]
    let truncated = 1
  endif

  let parts = [printf('%s: %s', a:question, s:Target(a:lnum1, a:lnum2))]
  if !empty(file)
    call add(parts, 'File: ' . file)
  endif
  call add(parts, '')
  call add(parts, '```' . &filetype)
  call extend(parts, lines)
  call add(parts, '```')
  if truncated
    call add(parts, printf('(показаны первые %d строк из %d — остальное прочитай из файла)',
          \ g:opencode_max_lines, total))
  endif
  return join(parts, "\n")
endfunction

function! s:OutWin() abort
  " Окно ответа уже открыто в этой вкладке — переиспользуем его
  if s:out_buf > 0 && bufexists(s:out_buf)
    let winnr = bufwinnr(s:out_buf)
    if winnr > 0
      execute winnr . 'wincmd w'
      return s:out_buf
    endif
    execute 'botright sbuffer ' . s:out_buf
    execute 'resize ' . g:opencode_answer_h
    setlocal winfixheight
    return s:out_buf
  endif

  execute 'botright ' . g:opencode_answer_h . 'new'
  let s:out_buf = bufnr('%')
  setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
  setlocal nonumber norelativenumber wrap nolist winfixheight
  silent execute 'file opencode://answer'
  nnoremap <buffer> <silent> q :close<CR>
  return s:out_buf
endfunction

function! s:OnOut(bufnr, seq, is_err, channel, msg) abort
  if !bufexists(a:bufnr) || a:seq != s:ask_seq
    return
  endif
  " убираем ANSI-последовательности; прогресс CLI перерисовывается через CR
  let msg = substitute(a:msg, '\e\[[0-9;?]*[ -/]*[@-~]', '', 'g')
  let parts = split(msg, '\r')
  let line = empty(parts) ? '' : parts[-1]
  if a:is_err && empty(substitute(line, '\s', '', 'g'))
    return
  endif
  try
    call appendbufline(a:bufnr, '$', line)
    call setbufvar(a:bufnr, '&modified', 0)
    let winid = bufwinid(a:bufnr)
    if winid > 0
      call win_execute(winid, 'silent! normal! G')
    endif
  catch
  endtry
endfunction

function! s:OnExit(bufnr, seq, job, status) abort
  if a:seq != s:ask_seq
    return
  endif
  let s:job = 0
  if a:status != 0 && bufexists(a:bufnr)
    call s:OnOut(a:bufnr, a:seq, 0, 0, '')
    call s:OnOut(a:bufnr, a:seq, 0, 0, printf('[opencode] процесс завершился с кодом %d', a:status))
  endif
endfunction

function! s:Ask(lnum1, lnum2, question) abort
  if !executable(g:opencode_cmd)
    echohl ErrorMsg | echomsg 'opencode.vim: команда не найдена: ' . g:opencode_cmd | echohl None
    return
  endif

  let question = substitute(a:question, '^\s\+\|\s\+$', '', 'g')
  if empty(question)
    try
      let question = input('OpenCode: ')
    catch /^Vim:Interrupt$/
      return
    endtry
    let question = substitute(question, '^\s\+\|\s\+$', '', 'g')
    if empty(question)
      return
    endif
  endif

  let target = s:Target(a:lnum1, a:lnum2)
  let prompt = s:BuildPrompt(a:lnum1, a:lnum2, question)
  let curwin = win_getid()
  let outbuf = s:OutWin()

  " предыдущий запрос ещё выполняется — останавливаем, его вывод больше не нужен
  let s:ask_seq += 1
  let seq = s:ask_seq
  if s:job isnot 0 && job_status(s:job) ==# 'run'
    call job_stop(s:job, 'term')
  endif

  silent call deletebufline(outbuf, 1, '$')
  call setbufline(outbuf, 1, [
        \ '# OpenCode: ' . question,
        \ '',
        \ '> `' . target . '`',
        \ '',
        \ ])
  call setbufvar(outbuf, '&modified', 0)
  call win_gotoid(curwin)

  " in_io: 'null' обязательно: без него stdin — открытый канал, и opencode run,
  " видя не-tty stdin, ждёт конца ввода (рассчитан на пайп) и ничего не отвечает
  let cmd = [g:opencode_cmd, 'run']
  if !empty(g:opencode_model)
    call extend(cmd, ['--model', g:opencode_model])
  endif
  call add(cmd, prompt)
  let job = job_start(cmd, {
        \ 'cwd': getcwd(),
        \ 'in_io': 'null',
        \ 'out_mode': 'nl',
        \ 'err_mode': 'nl',
        \ 'out_cb': function('s:OnOut', [outbuf, seq, 0]),
        \ 'err_cb': function('s:OnOut', [outbuf, seq, 1]),
        \ 'exit_cb': function('s:OnExit', [outbuf, seq]),
        \ })
  let s:job = job
  if job_status(job) ==# 'fail'
    let s:job = 0
    call s:OnOut(outbuf, seq, 1, 0, '[opencode] не удалось запустить ' . g:opencode_cmd)
  endif
endfunction

" ------------------------------------------------------------ выбор модели (,oa/,oe)

let s:models_cache = []

function! s:ModelComplete(arglead, cmdline, cursorpos) abort
  if empty(s:models_cache) && executable(g:opencode_cmd)
    let s:models_cache = filter(systemlist(g:opencode_cmd . ' models'), '!empty(v:val)')
  endif
  return filter(copy(s:models_cache), 'stridx(v:val, a:arglead) == 0')
endfunction

function! s:SetModel(model) abort
  let model = substitute(a:model, '^\s\+\|\s\+$', '', 'g')
  if empty(model)
    echomsg 'OpenCode: модель для ,oa/,oe — '
          \ . (empty(g:opencode_model) ? 'по умолчанию (opencode run)' : g:opencode_model)
    return
  endif
  if model ==# 'default' || model ==# 'reset'
    let g:opencode_model = ''
    echomsg 'OpenCode: модель сброшена на значение по умолчанию'
    return
  endif
  let g:opencode_model = model
  echomsg 'OpenCode: модель для ,oa/,oe — ' . g:opencode_model
endfunction

" ------------------------------------------------------------ команды и маппинги

command! -nargs=0 OpenCode call OpenCodeToggle()
command! -range=% -nargs=* OpenCodeAsk call s:Ask(<line1>, <line2>, <q-args>)
command! -nargs=? -complete=customlist,s:ModelComplete OpenCodeModel call s:SetModel(<q-args>)

if !get(g:, 'opencode_no_mappings', 0)
  nnoremap <silent> <leader>oo :OpenCode<CR>
  nnoremap <silent> <leader>oa :OpenCodeAsk<CR>
  xnoremap <silent> <leader>oa :OpenCodeAsk<CR>
  nnoremap <silent> <leader>oe :OpenCodeAsk Объясни этот код<CR>
  xnoremap <silent> <leader>oe :OpenCodeAsk Объясни этот код<CR>
endif
