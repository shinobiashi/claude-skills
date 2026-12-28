<?php
/**
 * PHP's own reading of what is code: the reference that compare-code-only.py holds code_only() of generate.py to.
 *
 * Run by compare-code-only.py, not by hand. stdin holds sources, each as "<bytes>\n" and that many bytes. stdout gets
 * "php-mask <PHP version>\n", then for each source "<bytes>\n" and its mask, or "-\n" when it is not valid PHP.
 *
 * The mask is the source with all but the code turned into spaces (newlines kept): inline HTML, comments, strings and
 * heredocs, with the code of a `{$...}` in them, as code_only() does. One space stands for one character when the
 * source is valid UTF-8, and for one byte when it is not. The `b` of a binary string (b"...", b'...', b<<<E) that is not
 * inside another one stays, as code_only() leaves it: PHP has it in the token of the string.
 *
 * @package wc-am-internal-license
 */

if ( ! function_exists( 'token_get_all' ) ) {
	fwrite( STDERR, "php-mask: this PHP has no tokenizer extension\n" );
	exit( 3 );
}

function php_mask( $source ) {
	try {
		$tokens = token_get_all( $source, TOKEN_PARSE );
	} catch ( Throwable $e ) {
		return null;
	}
	$any   = preg_match( '//u', $source ) ? '/[^\n]/u' : '/[^\n]/';
	$blank = array( T_INLINE_HTML, T_COMMENT, T_DOC_COMMENT, T_CONSTANT_ENCAPSED_STRING );
	$mask  = '';
	// What is open, innermost last: array( 's', quote ), array( 'h' ) for a heredoc, array( 'c', depth ) for a `{$` or `${`.
	$open = array();
	foreach ( $tokens as $token ) {
		$id   = is_array( $token ) ? $token[0] : null;
		$text = is_array( $token ) ? $token[1] : $token;
		$last = count( $open ) - 1;
		$top  = $last >= 0 ? $open[ $last ][0] : '';
		$skip = $last >= 0 || in_array( $id, $blank, true );
		$keep = '';
		if ( $last < 0 && preg_match( '/^[bB](?=[\'"]|<<<)/', $text ) && T_INLINE_HTML !== $id ) {
			$keep = $text[0];
		}
		// PHP gives the opening quote of an interpolated b"..." as one token: b".
		if ( null === $id && in_array( $text, array( '"', '`', 'b"', 'B"' ), true ) ) {
			if ( 's' === $top && $open[ $last ][1] === $text ) {
				array_pop( $open );
			} else {
				$open[] = array( 's', substr( $text, -1 ) );
			}
			$skip = true;
		} elseif ( T_START_HEREDOC === $id ) {
			$open[] = array( 'h' );
			$skip   = true;
		} elseif ( T_END_HEREDOC === $id ) {
			array_pop( $open );
		} elseif ( T_CURLY_OPEN === $id || T_DOLLAR_OPEN_CURLY_BRACES === $id ) {
			$open[] = array( 'c', 1 );
		} elseif ( null === $id && '{' === $text && 'c' === $top ) {
			++$open[ $last ][1];
		} elseif ( null === $id && '}' === $text && 'c' === $top ) {
			if ( 0 === --$open[ $last ][1] ) {
				array_pop( $open );
			}
		}
		if ( $skip ) {
			$text = preg_replace( $any, ' ', substr( $text, strlen( $keep ) ) );
			if ( null === $text ) {
				fwrite( STDERR, 'php-mask: preg_replace failed: ' . preg_last_error_msg() . "\n" );
				exit( 3 );
			}
		}
		$mask .= $skip ? $keep . $text : $text;
	}
	return $mask;
}

fwrite( STDOUT, 'php-mask ' . PHP_VERSION . "\n" );
while ( false !== ( $line = fgets( STDIN ) ) ) {
	$bytes  = (int) $line;
	$source = $bytes > 0 ? stream_get_contents( STDIN, $bytes ) : '';
	if ( strlen( $source ) !== $bytes ) {
		fwrite( STDERR, "php-mask: stdin ended inside a source\n" );
		exit( 3 );
	}
	$mask = php_mask( $source );
	fwrite( STDOUT, null === $mask ? "-\n" : strlen( $mask ) . "\n" . $mask );
}
