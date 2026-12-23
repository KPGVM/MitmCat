#ifndef MITMCAT_GO_H
#define MITMCAT_GO_H

#ifdef __cplusplus
extern "C" {
#endif

int mitmcat_start(int port, const char *log_path);
int mitmcat_set_body_dir(const char *path);
void mitmcat_stop(void);
char *mitmcat_captures_json(void);
char *mitmcat_captures_since_json(long long after_id);
void mitmcat_clear_captures(void);
char *mitmcat_log_tail(void);
void mitmcat_clear_log(void);
void mitmcat_free_string(char *s);

#ifdef __cplusplus
}
#endif

#endif
