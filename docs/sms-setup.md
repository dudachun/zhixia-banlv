# 阿里云短信接入

开源版默认使用 mock 短信登录，验证码固定为 `123456`，不会发送真实短信。

生产接入时，阿里云 AccessKey 必须只放在服务端，不能写入 iOS 客户端。

## 服务端环境变量

参考根目录 `.env.example`：

```env
ALIYUN_ACCESS_KEY_ID=replace-with-your-aliyun-access-key-id
ALIYUN_ACCESS_KEY_SECRET=replace-with-your-aliyun-access-key-secret
ALIYUN_SMS_SIGN_NAME=replace-with-your-sms-sign-name
ALIYUN_SMS_TEMPLATE_CODE=replace-with-your-sms-template-code
```

## 推荐接口

```text
POST /auth/sms/send
POST /auth/sms/verify
```

iOS 端已有对应调用结构。你需要在服务端实现：

- 手机号格式校验
- 图形验证或频控
- 验证码生成、缓存和过期
- 阿里云短信发送
- 验证码校验
- 登录态签发

## 注意事项

- 短信签名和模板需要在阿里云审核通过。
- 企业资质、签名实名报备、运营商报备状态会影响发送成功率。
- 不要在客户端返回详细供应商错误，避免泄露内部配置。

